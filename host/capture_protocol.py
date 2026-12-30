"""Stage11 !11 wire codec. No port is opened or command retried here.

The caller owns the serial port, LF resynchronization and response timeout.
After an uncertain arm acknowledgement, drain/resynchronize then query its
persisted identity; never automatically repeat the arm or generate stimulus.
"""
from dataclasses import dataclass
import re

from capture_record import CaptureRecord, State, StaleResult, parse_record, uint


def session_number(value):
    if type(value) is not str or not re.fullmatch(r"[0-9a-fA-F]{16}", value):
        raise ValueError("session must be 16 hexadecimal digits")
    number = int(value, 16)
    if not number:
        raise ValueError("zero session is reserved")
    return number


@dataclass(frozen=True)
class Command:
    opcode: str
    session: int = 0
    test_id: int = 0
    arm_timeout: int = 0
    response_timeout: int = 0
    required_mask: int = 3
    reference_mode: int = 0
    fault_delay: int = 0
    fault_width: int = 0

    def __post_init__(self):
        if self.opcode not in ("V", "I", "S", "A", "Q", "C", "E"):
            raise ValueError("unknown capture command")
        for name, bits in (("session", 64), ("test_id", 32), ("arm_timeout", 32), ("response_timeout", 32)):
            uint(getattr(self, name), bits, name)
        if self.opcode in "VI":
            if self.session or self.test_id or self.arm_timeout or self.response_timeout:
                raise ValueError("read-only inventory command carries arguments")
        else:
            if not self.session:
                raise ValueError("nonzero session required")
            if self.opcode == "S":
                if self.test_id or self.arm_timeout or self.response_timeout:
                    raise ValueError("session command carries test arguments")
            elif not self.test_id:
                raise ValueError("nonzero test ID required")
        if self.opcode == "A":
            if not self.arm_timeout or not self.response_timeout:
                raise ValueError("timeouts must be positive cycle counts")
            uint(self.required_mask,2,'required_mask')
            uint(self.reference_mode,1,'reference_mode')
            uint(self.fault_delay,32,'fault_delay')
            uint(self.fault_width,32,'fault_width')
            if self.required_mask==0 or (self.reference_mode==0 and (self.fault_delay or self.fault_width)) or (self.reference_mode==1 and not self.fault_width):
                raise ValueError('invalid channel mask/reference/pulse configuration')
        elif self.arm_timeout or self.response_timeout:
            raise ValueError("only arm carries timeouts")
        elif (self.required_mask,self.reference_mode,self.fault_delay,self.fault_width)!=(3,0,0,0):
            raise ValueError('only arm carries acquisition configuration')

    @property
    def wire(self):
        payload = ""
        if self.opcode not in "VI":
            payload = f"{self.session:016X}"
        if self.opcode in "AQCE":
            payload += f"{self.test_id:08X}"
        if self.opcode == "A":
            payload += f"{self.arm_timeout:08X}{self.response_timeout:08X}"
            payload += f"{self.required_mask:X}{self.reference_mode:X}{self.fault_delay:08X}{self.fault_width:08X}"
        return f"!{self.opcode}{payload}\r\n".encode("ascii")


@dataclass(frozen=True)
class Reply:
    opcode: str
    code: int
    requested_session: int
    requested_id: int
    last_id: int
    duplicate_bits: int
    inputs_ready: bool
    busy: bool
    transport_overrun: bool
    clock_hz: int
    capabilities: int
    record: CaptureRecord
    cancel_reason: int
    reference_mode: int
    fault_delay: int
    fault_width: int


class DeviceRejected(ValueError):
    def __init__(self, reply):
        self.reply = reply
        super().__init__(f"capture command rejected: code {reply.code}")


_FORMAT = re.compile(rb"!11 ([VISAQCE?]) ([0-9]) ([0-9A-F]{16}) ([0-9A-F]{8}) ([0-9A-F]{16}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{4}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{8}) ([0-9A-F]{4}) ([0-3]) ([01]) ([0-9A-F]{8}) ([0-9A-F]{8})\r\n")


def parse_reply(raw: bytes) -> Reply:
    if type(raw) is not bytes or len(raw) != 138:
        raise ValueError("expected one complete 138-byte !11 reply including CRLF")
    match = _FORMAT.fullmatch(raw)
    if match is None:
        raise ValueError("unsupported version or malformed capture frame")
    opcode = match[1].decode("ascii")
    if opcode == " ":
        raise ValueError("invalid opcode")
    code, req_session, req_id, session, last, test, flags, fault, stop, elapsed, clock, caps, mask, reference, delay, width = (
        int(group, 16) for group in match.groups()[1:])
    reason = flags >> 14
    if not clock or caps != 0x007F:
        raise ValueError("unsupported flags, clock or capabilities")
    record = parse_record(dict(session_id=f"{session:016x}", test_id=test,
                               session_valid=(flags >> 10) & 1, result_present=(flags >> 9) & 1,
                               state=flags & 15, reference_seen=(flags >> 8) & 1,
                               valid_bits=(flags >> 4) & 3, fault_cycles=fault,
                               stop_cycles=stop, elapsed_cycles=elapsed,required_mask=mask))
    if (reference==0 and (delay or width)) or (reference==1 and not width) or (not record.result_present and reference):
        raise ValueError('invalid reference configuration in snapshot')
    duplicate = (flags >> 6) & 3
    if reason and record.state != State.CANCELLED:
        raise ValueError("cancellation reason without cancelled result")
    busy = bool(flags & 0x1000)
    if last != test or duplicate & ~record.valid_bits or busy != (record.state in (State.ARMED, State.MEASURING)):
        raise ValueError("inconsistent snapshot metadata")
    if (opcode == "?") != (code == 8):
        raise ValueError("parser error opcode/code mismatch")
    if opcode in "VI?" and (req_session or req_id):
        raise ValueError("unexpected echoed identity")
    if opcode == "S" and req_id:
        raise ValueError("session reply carries a test ID")
    return Reply(opcode, code, req_session, req_id, last, duplicate, bool(flags & 0x800),
                 busy, bool(flags & 0x2000), clock, caps, record, reason,reference,delay,width)


def validate_configuration(reply, arm_command):
    actual=(reply.record.required_mask,reply.reference_mode,reply.fault_delay,reply.fault_width)
    expected=(arm_command.required_mask,arm_command.reference_mode,arm_command.fault_delay,arm_command.fault_width)
    if actual!=expected:
        raise StaleResult('Configuration does not match the persisted numbered arm intent')


def validate_reply(raw: bytes, command: Command) -> Reply:
    reply = parse_reply(raw)
    if (reply.opcode, reply.requested_session, reply.requested_id) != (command.opcode, command.session, command.test_id):
        raise StaleResult("应答与请求不匹配；不能认领为本次应答。")
    if reply.code:
        raise DeviceRejected(reply)
    if command.opcode == "E" and reply.capabilities != 0x007F:
        raise ValueError("device does not support numbered stimulus execution")
    if command.opcode in "AQCE":
        reply.record.require_identity(f"{command.session:016x}", command.test_id)
        if command.opcode=='A':validate_configuration(reply,command)
    elif command.opcode == "S":
        if not reply.record.session_valid or int(reply.record.session_id, 16) != command.session:
            raise StaleResult("session acknowledgement did not establish the requested session")
    return reply


def exchange(command: Command, write, read_frame, *, persist_intent=None) -> Reply:
    """One transaction on an already synchronized, exclusively owned transport.

    write must return the number of bytes written; read_frame returns one CRLF
    frame or raises TimeoutError. Persist intent durably before arm AND execute.
    Errors propagate without retransmission, including partial writes.
    """
    if command.opcode in "AE":
        if persist_intent is None:
            raise ValueError("persist arm/execute intent before sending")
        persist_intent(command)
    if write(command.wire) != len(command.wire):
        raise IOError("partial write; outcome uncertain, do not retry automatically")
    return validate_reply(read_frame(), command)
