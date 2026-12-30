from pathlib import Path
import unittest

from capture_protocol import Command, DeviceRejected, exchange, parse_reply, session_number, validate_reply
from capture_record import StaleResult

SID = 0x0123456789ABCDEF


def frame(op="Q", code=0, req_session=SID, req_id=1, session=SID, last=1,
          test=1, flags=0xF33, fault=10, stop=21, elapsed=21, clock=50_000_000, caps=127, mask=None, reference=0, delay=0, width=0):
    if mask is None: mask=3 if flags & 0x200 else 0
    return (f"!11 {op} {code:X} {req_session:016X} {req_id:08X} {session:016X} {last:08X} {test:08X} "
            f"{flags:04X} {fault:08X} {stop:08X} {elapsed:08X} {clock:08X} {caps:04X} {mask:X} {reference:X} {delay:08X} {width:08X}\r\n").encode()


class ProtocolTests(unittest.TestCase):
    def test_wire_commands(self):
        self.assertEqual(Command("V").wire, b"!V\r\n")
        self.assertEqual(Command("I").wire, b"!I\r\n")
        self.assertEqual(Command("S", SID).wire, b"!S0123456789ABCDEF\r\n")
        self.assertEqual(Command("A", SID, 1, 100, 200).wire,
                         b"!A0123456789ABCDEF0000000100000064000000C8300000000000000000\r\n")
        self.assertEqual(Command("C", SID, 1).wire, b"!C0123456789ABCDEF00000001\r\n")
        self.assertEqual(session_number("0123456789abcdef"), SID)

    def test_command_ranges_and_reserved_values(self):
        for args in (("X",), ("S", 0), ("Q", SID, 0), ("Q", SID, True), ("V", SID),
                     ("A", SID, 1, 0, 1), ("A", SID, 1, 1, 2**32), ("C", SID, 1, 2),
                     ("S", SID, 1), ("A", 2**64, 1, 1, 1)):
            with self.subTest(args=args), self.assertRaises(ValueError):
                Command(*args)
        for value in ("0"*16, "xyz", 1, True):
            with self.assertRaises(ValueError):
                session_number(value)

    def test_terminal_identity_and_measurements(self):
        r = validate_reply(frame(), Command("Q", SID, 1))
        self.assertTrue(r.record.terminal)
        self.assertEqual(r.record.measurements, dict(external_fault_cycles=10, external_stop_cycles=21))
        self.assertEqual(r.clock_hz, 50_000_000)

    def test_truncated_extra_wrong_version_and_legacy(self):
        for raw in (frame()[:-1], frame()+b"x", frame().replace(b"!11", b"!09"),
                    frame().replace(b"\r\n", b"\n"), b"W=00000000\r\n", frame().decode()):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                parse_reply(raw)

    def test_corrupt_snapshot_metadata(self):
        for fields in (dict(flags=0xCF33), dict(flags=0x1F33), dict(flags=0xF03),
                       dict(clock=0), dict(caps=0), dict(last=2), dict(fault=22),
                       dict(flags=0xE01, fault=0, stop=0, elapsed=0),
                       dict(flags=0xF96, stop=0, elapsed=20), dict(op="?"),
                       dict(op="V"), dict(op="S")):
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                parse_reply(frame(**fields))

    def test_stale_echo_and_stale_record(self):
        for fields in (dict(op="A"), dict(req_id=2), dict(req_session=SID+1),
                       dict(session=SID+1), dict(test=2, last=2)):
            with self.subTest(fields=fields), self.assertRaises(StaleResult):
                validate_reply(frame(**fields), Command("Q", SID, 1))

    def test_rejection_keeps_snapshot_but_is_not_success(self):
        with self.assertRaises(DeviceRejected) as caught:
            validate_reply(frame(code=7), Command("Q", SID, 1))
        self.assertEqual(caught.exception.reply.code, 7)

    def test_partial_timeout_is_terminal_not_complete(self):
        r = parse_reply(frame(flags=0xF15, stop=0, elapsed=100))
        self.assertTrue(r.record.terminal)
        self.assertIsNone(r.record.measurements["external_stop_cycles"])

    def test_persist_before_arm_and_no_retry_after_lost_ack(self):
        events = []
        arm = Command("A", SID, 1, 100, 200)
        def persist(command):
            events.append(("persist", command))
        def write(raw):
            events.append(("write", raw))
            return len(raw)
        def lost():
            raise TimeoutError("ack lost")
        with self.assertRaises(TimeoutError):
            exchange(arm, write, lost, persist_intent=persist)
        self.assertEqual([event[0] for event in events], ["persist", "write"])
        # Caller has explicitly drained/resynchronized the transport. Query the
        # persisted ID, not another arm; a terminal result can still be recovered.
        result = exchange(Command("Q", SID, 1), write, lambda: frame())
        self.assertTrue(result.record.terminal)
        self.assertTrue(events[-1][1].startswith(b"!Q"))
        self.assertEqual(sum(e[0] == "write" and e[1].startswith(b"!A") for e in events), 1)

    def test_persistence_failure_and_short_write(self):
        sent = []
        def fail(command):
            raise OSError("disk full")
        with self.assertRaises(OSError):
            exchange(Command("A", SID, 1, 100, 200), sent.append, lambda: frame(), persist_intent=fail)
        self.assertEqual(sent, [])
        with self.assertRaises(ValueError):
            exchange(Command("A", SID, 1, 100, 200), sent.append, lambda: frame())
        with self.assertRaises(IOError):
            exchange(Command("Q", SID, 1), lambda raw: 1, lambda: self.fail("must not read"))

    def test_execute_identity_capability_and_rejection(self):
        command = Command("E", SID, 1)
        self.assertEqual(command.wire, b"!E0123456789ABCDEF00000001\r\n")
        self.assertEqual(validate_reply(frame(op="E", caps=127), command).code, 0)
        with self.assertRaises(ValueError):
            validate_reply(frame(op="E",caps=31), command)
        with self.assertRaises(DeviceRejected):
            validate_reply(frame(op="E", code=9, caps=127), command)
        with self.assertRaises(StaleResult):
            validate_reply(frame(op="E", caps=127, req_id=2), command)

    def test_cancel_reason_is_typed_and_terminal(self):
        for reason in (1, 2, 3):
            reply = parse_reply(frame(flags=0xF16 | (reason << 14), stop=0, caps=127))
            self.assertEqual(reply.cancel_reason, reason)
        for flags, caps in ((0x4F33, 127), (0x4F16, 31)):
            with self.assertRaises(ValueError):
                parse_reply(frame(flags=flags, caps=caps))

    def test_execute_intent_persists_once_even_when_ack_is_lost(self):
        events = []
        command = Command("E", SID, 1)
        def write(raw):
            events.append("write")
            return len(raw)
        def lost():
            raise TimeoutError("lost execute acknowledgement")
        with self.assertRaises(TimeoutError):
            exchange(command, write, lost, persist_intent=lambda c: events.append("persist"))
        self.assertEqual(events, ["persist", "write"])
        with self.assertRaises(ValueError):
            exchange(command, write, lost)
        def failed_persist(c):
            raise OSError("disk full")
        with self.assertRaises(OSError):
            exchange(command, write, lost, persist_intent=failed_persist)
        self.assertEqual(events, ["persist", "write"])

