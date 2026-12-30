import json
import unittest
from capture_protocol import Command,parse_reply,validate_reply,validate_configuration
from capture_record import StaleResult
from capture_client import reply_view
from test_capture_protocol import SID,frame
import test_capture_client as client_tests
from test_capture_client import snapshot

class MaskTests(unittest.TestCase):
    def test_offline_arm_preparation(self):
        from offline_tool import prepare_arm
        plan=prepare_arm('0123456789ABCDEF',1,1000,500,2,1,20,8)
        self.assertFalse(plan['hardware_accessed'])
        self.assertEqual(bytes.fromhex(plan['wire_hex']),Command('A',SID,1,1000,500,2,1,20,8).wire)

    def test_offline_decode_does_not_claim_ownership(self):
        import tempfile
        from pathlib import Path
        from offline_tool import decode_transcript
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'wire.txt'
            path.write_bytes(frame(flags=0xF13,stop=0,mask=1,reference=1,delay=20,width=8))
            result=decode_transcript(path)
        self.assertFalse(result['ownership_verified'])
        self.assertIsNone(result['replies'][0]['snapshot']['measurements']['external_stop_cycles'])

    def test_single_channel_results(self):
        for mask in (1,2,3):
            r=parse_reply(frame(mask=mask,flags=0xF03|(mask<<4),fault=10 if mask&1 else 0,stop=21 if mask&2 else 0))
            self.assertTrue(r.record.terminal)
            self.assertEqual(r.record.measurements['external_fault_cycles'],10 if mask&1 else None)
            self.assertEqual(r.record.measurements['external_stop_cycles'],21 if mask&2 else None)

    def test_false_completion_and_unused_measurement_rejected(self):
        for fields in (dict(mask=0),dict(mask=1),dict(mask=2),dict(mask=3,flags=0xF13,stop=0),dict(mask=1,flags=0xF15,stop=0)):
            with self.subTest(fields=fields),self.assertRaises(ValueError):parse_reply(frame(**fields))

    def test_config_validation_and_wire(self):
        c=Command('A',SID,1,100,200,2,1,50,7)
        self.assertEqual(len(c.wire),62)
        self.assertTrue(c.wire.endswith(b'210000003200000007\r\n'))
        for changes in (dict(required_mask=0),dict(required_mask=4),dict(required_mask=True),dict(reference_mode=2),dict(reference_mode=1),dict(fault_width=1),dict(fault_delay=1)):
            with self.subTest(changes=changes),self.assertRaises(ValueError):Command('A',SID,1,100,200,**changes)

    def test_old_protocol_and_inconsistent_reference_rejected(self):
        for raw in (frame().replace(b'!11',b'!10'),frame(reference=1),frame(width=5),frame(delay=3),frame(reference=1,width=5,mask=0,flags=0xC00,test=0,last=0,fault=0,stop=0,elapsed=0)):
            with self.assertRaises(ValueError):parse_reply(raw)

    def test_same_identity_wrong_config_rejected(self):
        arm=Command('A',SID,1,100,100,1,1,20,8)
        for fields in (dict(mask=2),dict(reference=0,delay=0,width=0),dict(delay=21),dict(width=9)):
            values=dict(mask=1,reference=1,delay=20,width=8,flags=0x1E01,fault=0,stop=0,elapsed=0)
            values.update(fields)
            with self.assertRaises(StaleResult):validate_reply(frame(op='A',**values),arm)

# Use the same persistence-enforcing fake wire, with non-default acquisition intent.
class FaultClientTests(unittest.TestCase):
    setUp=client_tests.ClientTests.setUp
    plan=client_tests.ClientTests.plan
    restore=client_tests.ClientTests.restore
    identity_replies=client_tests.ClientTests.identity_replies
    def test_fault_config_survives_lost_execute_and_restart(self):
        self.plan(*snapshot(),frame(op='A',flags=0x1E01,fault=0,stop=0,elapsed=0,mask=1,reference=1,delay=20,width=8),TimeoutError())
        with self.assertRaises(TimeoutError):self.client.start(1000,500,required_mask=1,reference_mode=1,fault_delay=20,fault_width=8)
        self.restore()
        command=self.client.armed_commands[(SID,1)]
        self.assertEqual((command.required_mask,command.reference_mode,command.fault_delay,command.fault_width),(1,1,20,8))
        self.plan(*self.identity_replies(),frame(flags=0xF13,stop=0,mask=1,reference=1,delay=20,width=8))
        self.client.identify();view=reply_view(self.client.query())
        self.assertEqual(view['reference_name'],'FAULT_COMMAND_SAMPLED_EDGE')
        self.assertIsNone(view['measurements']['external_stop_cycles'])
        self.assertEqual([w[:2] for w in self.wire.writes],[b'!V',b'!I',b'!Q'])

    def test_query_cannot_relabel_reference(self):
        self.plan(frame(op='A',flags=0x1E01,fault=0,stop=0,elapsed=0,mask=1,reference=1,delay=20,width=8),frame(flags=0xF13,stop=0,mask=1))
        self.client.transact(Command('A',SID,1,100,100,1,1,20,8))
        with self.assertRaises(StaleResult):self.client.query()
        self.assertEqual(self.client.pending,(SID,1))
        self.assertEqual(self.journal.events[-1]['kind'],'raw')

    def test_restart_checks_config_even_on_held_query(self):
        self.plan(frame(op='A',flags=0x1E01,fault=0,stop=0,elapsed=0),frame(),frame())
        self.client.transact(Command('A',SID,1,100,100));self.client.query();self.client.query()
        rows=[json.loads(x) for x in self.path.read_text().splitlines()]
        next(x for x in reversed(rows) if x['kind']=='raw')['hex']=frame(reference=1,width=8).hex()
        self.path.write_text('\n'.join(json.dumps(x) for x in rows)+'\n')
        with self.assertRaises(StaleResult):self.restore()
