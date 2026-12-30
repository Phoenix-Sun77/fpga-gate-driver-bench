"""Host fault injection tests. Fake transport never opens a serial port."""
from collections import deque
import json
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from capture_client import CaptureClient, Journal, ProcessLock, load_transcript, reply_view
from capture_protocol import Command, DeviceRejected
from capture_record import StaleResult
from test_capture_protocol import SID, frame


def response(op="Q", **kw):
    return frame(op=op, **dict(dict(caps=127), **kw))


def empty(op="S", **kw):
    return response(op, **dict(dict(req_id=0, last=0, test=0, flags=0xC00,
                                   fault=0, stop=0, elapsed=0), **kw))


def armed(op="A"):
    return response(op, flags=0x1E01, fault=0, stop=0, elapsed=0)


class FakeWire:
    def __init__(self, journal, *replies):
        self.journal, self.replies = journal, deque(replies)
        self.writes = []
        self.short = False
        self.syncs = 0

    def write(self, wire):
        # Prove disk persistence precedes transmission, not merely memory append.
        event = json.loads(self.journal.path.read_text(encoding="utf-8").splitlines()[-1])
        assert event["kind"] == "intent" and event["wire"] == wire.hex()
        self.writes.append(wire)
        return len(wire) - int(self.short)

    def read_frame(self):
        item = self.replies.popleft()
        if isinstance(item, Exception):
            raise item
        return item

    def synchronize(self):
        self.syncs += 1


def snapshot(stim=(2, 100, 25, 40, 50, 60), status=b"R0 F0 V0 L0 B0 O0\r\n"):
    return [status, b"G D=017D7840 S=004C4B40 L=05F5E100 F=00989680 O=0\r\n",
            ("H M=%08X P=%08X H=%08X A=%08X G=%08X B=%08X O=0\r\n" % tuple(stim)).encode()]


class ClientTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "journal.jsonl"
        self.journal = Journal(self.path)
        self.wire = FakeWire(self.journal, empty())
        self.client = CaptureClient(self.journal, self.wire)
        self.client.identified = True
        self.client.transact(Command("S", SID))

    def plan(self, *items):
        self.wire.replies.extend(items)

    def restore(self):
        journal = Journal(self.path)
        wire = FakeWire(journal)
        client = CaptureClient(journal, wire)
        self.journal, self.wire, self.client = journal, wire, client

    def identity_replies(self, reset=False):
        kwargs = dict(req_session=0, req_id=0)
        if reset:
            kwargs.update(session=0, flags=0x800)
        return [empty(op, **kwargs) for op in ("V", "I")]

    def test_late_query_completes_without_observing_busy(self):
        self.plan(*snapshot(), armed(), armed("E"), response())
        self.client.start(1000, 500)
        result = self.client.wait_terminal(threading.Event())
        self.assertEqual(result.record.state.name, "COMPLETE")
        self.assertIsNone(self.client.pending)
        self.assertEqual(sum(x.startswith(b"!E") for x in self.wire.writes), 1)
        self.assertEqual(self.client.next_id, 2)

    def test_execute_lost_ack_restart_only_queries_same_identity(self):
        self.plan(*snapshot(), armed(), TimeoutError("lost E ack"))
        with self.assertRaises(TimeoutError):
            self.client.start(1000, 500)
        self.assertEqual(self.client.pending, (SID, 1))
        self.restore()
        self.assertEqual(self.client.pending, (SID, 1))
        self.plan(*self.identity_replies(), response())
        self.client.identify()
        self.client.query()
        self.assertEqual(self.wire.writes, [b"!V\r\n", b"!I\r\n", Command("Q", SID, 1).wire])
        self.assertIsNone(self.client.pending)

    def test_lost_arm_ack_never_executes_and_blocks_new_session(self):
        self.plan(*snapshot(), TimeoutError("lost A ack"))
        with self.assertRaises(TimeoutError):
            self.client.start(1000, 500)
        with self.assertRaises(RuntimeError):
            self.client.new_session()
        with self.assertRaises(RuntimeError):
            self.client.start(1000, 500)
        self.assertFalse(any(x.startswith(b"!E") for x in self.wire.writes))

    def test_early_terminal_arm_does_not_execute(self):
        self.plan(*snapshot(), response("A", flags=0xE07, fault=0, stop=0, elapsed=0))
        self.assertEqual(self.client.start(1000, 500).record.state.name, "EARLY")
        self.assertFalse(any(x.startswith(b"!E") for x in self.wire.writes))

    def test_partial_timeout_keeps_invalid_endpoint_none(self):
        self.plan(armed(), response(flags=0xF15, stop=0, elapsed=100))
        self.client.transact(Command("A", SID, 1, 100, 100))
        view = reply_view(self.client.query())
        self.assertTrue(view["terminal"])
        self.assertEqual(view["state"], "RESPONSE_TIMEOUT")
        self.assertIsNone(view["measurements"]["external_stop_cycles"])
        self.assertIsNone(view["nominal_ns"]["external_stop_cycles"])

    def test_cancel_retains_partial_data_and_reason(self):
        self.plan(armed(), response("C", flags=0x4F16, stop=0, elapsed=100))
        self.client.transact(Command("A", SID, 1, 100, 100))
        self.assertEqual(self.client.cancel().cancel_reason, 1)
        self.assertIsNone(self.client.pending)
        self.assertEqual(self.client.latest.record.measurements["external_fault_cycles"], 10)

    def test_cancel_wait_sends_only_one_cancel(self):
        self.plan(armed(), armed("C"), response(flags=0x4E06, fault=0, stop=0, elapsed=0))
        self.client.transact(Command("A", SID, 1, 100, 100))
        event = threading.Event(); event.set()
        self.client.wait_terminal(event)
        self.assertEqual(sum(x.startswith(b"!C") for x in self.wire.writes), 1)

    def test_reset_is_not_completion_and_requires_explicit_loss(self):
        self.plan(armed())
        self.client.transact(Command("A", SID, 1, 100, 100))
        self.plan(*self.identity_replies(reset=True), empty("Q", req_id=1, session=0, flags=0x800))
        self.client.identify()
        self.assertFalse(self.client.session_ready)
        with self.assertRaises(StaleResult):
            self.client.query()
        self.assertEqual(self.client.pending, (SID, 1))
        self.plan(*self.identity_replies(reset=True))
        self.client.close_lost()
        self.assertIsNone(self.client.pending)
        self.assertEqual(self.journal.events[-1]["kind"], "lost")

    def test_existing_result_cannot_be_discarded_as_lost(self):
        self.plan(armed())
        self.client.transact(Command("A", SID, 1, 100, 100))
        self.plan(*[response(op, req_session=0, req_id=0) for op in ("V", "I")])
        with self.assertRaises(RuntimeError):
            self.client.close_lost()
        self.assertEqual(self.client.pending, (SID, 1))

    def test_stale_response_retains_pending_and_raw_evidence(self):
        self.plan(armed(), response(req_id=2))
        self.client.transact(Command("A", SID, 1, 100, 100))
        with self.assertRaises(StaleResult):
            self.client.query()
        self.assertFalse(self.client.identified)
        self.assertEqual(self.client.pending, (SID, 1))
        self.assertEqual(self.journal.events[-1]["kind"], "raw")

    def test_partial_write_keeps_intent_without_retry(self):
        self.wire.short = True
        with self.assertRaises(IOError):
            self.client.transact(Command("A", SID, 1, 100, 100))
        self.assertEqual(len(self.wire.writes), 2)
        self.assertEqual(self.client.pending, (SID, 1))

    def test_persistence_failure_prevents_wire_and_poison_blocks_next(self):
        before = len(self.wire.writes)
        with patch("capture_client.os.fsync", side_effect=OSError("disk")):
            with self.assertRaises(OSError):
                self.client.transact(Command("A", SID, 1, 100, 100))
        with self.assertRaises(OSError):
            self.client.transact(Command("A", SID, 1, 100, 100))
        self.assertEqual(len(self.wire.writes), before)

    def test_raw_save_failure_cannot_claim_result(self):
        self.plan(armed())
        original = self.journal.append
        def fail_raw(kind, **data):
            if kind == "raw":
                raise OSError("disk full")
            return original(kind, **data)
        with patch.object(self.journal, "append", side_effect=fail_raw):
            with self.assertRaises(OSError):
                self.client.transact(Command("A", SID, 1, 100, 100))
        self.assertEqual(self.client.pending, (SID, 1))
        self.assertIsNone(self.client.latest)

    def test_restore_reparses_raw_instead_of_trusting_summary(self):
        self.plan(armed())
        self.client.transact(Command("A", SID, 1, 100, 100))
        rows = [json.loads(x) for x in self.path.read_text(encoding="utf-8").splitlines()]
        next(x for x in reversed(rows) if x["kind"] == "raw")["hex"] = b"bad".hex()
        self.path.write_text("\n".join(json.dumps(x) for x in rows)+"\n", encoding="utf-8")
        with self.assertRaises(ValueError):
            self.restore()

    def test_torn_journal_fails_closed(self):
        with self.path.open("a", encoding="utf-8") as stream:
            stream.write('{"seq":')
        with self.assertRaises(ValueError):
            Journal(self.path)

    def test_lost_session_ack_can_recover_by_inventory(self):
        self.plan(TimeoutError("lost S"))
        with self.assertRaises(TimeoutError):
            self.client.transact(Command("S", SID))
        self.restore()
        self.assertFalse(self.client.session_ready)
        self.plan(*self.identity_replies())
        self.client.identify()
        self.assertTrue(self.client.session_ready)
        self.assertFalse(any(x.startswith(b"!S") for x in self.wire.writes))

    def test_number_exhaustion_fails_before_any_io(self):
        self.client.next_id = 2**32
        count = len(self.wire.writes)
        with self.assertRaises(ValueError):
            self.client.start(100, 100)
        self.assertEqual(len(self.wire.writes), count)

    def test_next_arm_first_saves_previous_held_query(self):
        self.plan(armed(), response())
        self.client.transact(Command("A", SID, 1, 100, 100))
        self.client.query()
        self.plan(response(), *snapshot(), response("A", req_id=2, last=2, test=2,
                                                  flags=0xE07, fault=0, stop=0, elapsed=0))
        before = len(self.wire.writes)
        self.client.start(100, 100)
        self.assertEqual(self.wire.writes[before], Command("Q", SID, 1).wire)
        self.assertEqual(self.client.latest.record.test_id, 2)

    def test_legacy_configuration_readback_and_write_order(self):
        values = [2, 200, 150, 40, 50, 60]
        order = [1, 2, 3, 4, 5, 0]
        acks = [f"A{16+i:02X}={values[i]:08X} E0 O0\r\n".encode() for i in order]
        self.plan(*snapshot(), *acks, *snapshot(values))
        self.assertEqual(self.client.configure_stimulus(values)["stimulus"], values)
        writes = [x for x in self.wire.writes if x.startswith(b"P")]
        self.assertTrue(writes[0].startswith(b"P11="))
        self.assertTrue(writes[-1].startswith(b"P10="))

    def test_running_device_prevents_arm_or_configuration(self):
        for method in (lambda: self.client.start(100, 100),
                       lambda: self.client.configure_stimulus([2, 100, 25, 40, 50, 60])):
            self.plan(*snapshot(status=b"R1 F0 V0 L0 B0 O0\r\n"))
            with self.assertRaises(RuntimeError):
                method()
        self.assertFalse(any(x.startswith((b"!A", b"P")) for x in self.wire.writes))

    def test_device_rejection_not_success_and_keeps_identity(self):
        self.plan(armed(), response("E", code=9, flags=0x1E01, fault=0, stop=0, elapsed=0))
        self.client.transact(Command("A", SID, 1, 100, 100))
        with self.assertRaises(DeviceRejected):
            self.client.transact(Command("E", SID, 1))
        self.assertEqual(self.client.pending, (SID, 1))

    def test_wrong_capabilities_and_overrun_rejected(self):
        for fields in (dict(caps=15), dict(flags=0x2F33)):
            self.client.identified = True
            self.plan(response(**fields))
            with self.assertRaises(ValueError):
                self.client.transact(Command("Q", SID, 1))
            self.assertFalse(self.client.identified)

    def test_second_controller_lock_is_rejected(self):
        path = Path(self.temp.name) / "controller.lock"
        lock = ProcessLock(path)
        try:
            with self.assertRaises((RuntimeError, OSError)):
                ProcessLock(path)
        finally:
            lock.close()


if __name__ == "__main__":
    unittest.main()
