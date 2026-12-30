"""Transport-independent stage11 snapshot contract; no serial access here.

Session IDs are host-generated, nonzero, never reused across sessions, and
persisted alongside the intended test ID BEFORE submitting an arm command.
Receiving a terminal record means acquisition ended, not that a DUT passed.
"""
from dataclasses import dataclass
from enum import IntEnum
import re


class State(IntEnum):
    EMPTY = 0
    ARMED = 1
    MEASURING = 2
    COMPLETE = 3
    ARM_TIMEOUT = 4
    RESPONSE_TIMEOUT = 5
    CANCELLED = 6
    EARLY = 7


class StaleResult(ValueError):
    """Snapshot does not belong to the exact outstanding test."""


def uint(value, bits, name):
    if type(value) is not int or not 0 <= value < (1 << bits):
        raise ValueError(f"{name}: expected unsigned {bits}-bit integer")
    return value


@dataclass(frozen=True)
class CaptureRecord:
    session_id: str
    test_id: int
    session_valid: int
    result_present: int
    state: State
    reference_seen: int
    valid_bits: int
    fault_cycles: int
    stop_cycles: int
    elapsed_cycles: int
    required_mask: int

    @property
    def terminal(self):
        return self.result_present == 1 and self.state >= State.COMPLETE

    @property
    def measurements(self):
        # Missing evidence is None, never an invented zero-delay measurement.
        return {
            "external_fault_cycles": self.fault_cycles if self.valid_bits & 1 else None,
            "external_stop_cycles": self.stop_cycles if self.valid_bits & 2 else None,
        }

    def require_identity(self, expected_session: str, expected_id: int):
        if not isinstance(expected_session, str) or not re.fullmatch(r"[0-9a-fA-F]{16}", expected_session):
            raise ValueError("expected session must be 16 hexadecimal digits")
        uint(expected_id, 32, "expected_id")
        if expected_id == 0 or int(expected_session, 16) == 0:
            raise ValueError("zero identity is reserved")
        if not self.session_valid or not self.result_present or self.session_id != expected_session.lower() or self.test_id != expected_id:
            raise StaleResult("结果不属于本次测试，或设备已复位；不得作为本次结果，也不得自动重发触发。")
        return self


def parse_record(data: dict) -> CaptureRecord:
    if type(data) is not dict or set(data) != set(CaptureRecord.__dataclass_fields__):
        raise ValueError("snapshot fields missing or unexpected")
    session = data["session_id"]
    if type(session) is not str or not re.fullmatch(r"[0-9a-fA-F]{16}", session):
        raise ValueError("session_id must contain 16 hexadecimal digits")
    values = dict(data, session_id=session.lower())
    for key in ("session_valid", "result_present", "reference_seen"):
        uint(values[key], 1, key)
    uint(values["valid_bits"], 2, "valid_bits")
    uint(values["required_mask"], 2, "required_mask")
    uint(values["state"], 3, "state")
    values["state"] = State(values["state"])
    for key in ("test_id", "fault_cycles", "stop_cycles", "elapsed_cycles"):
        uint(values[key], 32, key)
    r = CaptureRecord(**values)
    if not r.session_valid:
        if int(r.session_id, 16) != 0 or r.result_present:
            raise ValueError("invalidated session carries identity/result")
    elif int(r.session_id, 16) == 0:
        raise ValueError("valid session cannot be zero")
    if r.result_present:
        if r.test_id == 0 or r.state == State.EMPTY or r.required_mask==0:
            raise ValueError("present record requires an allocated test")
    elif r.test_id or r.state != State.EMPTY or r.reference_seen or r.valid_bits or r.elapsed_cycles or r.required_mask:
        raise ValueError("empty record carries test data")
    if r.valid_bits and not r.reference_seen:
        raise ValueError("response measurement lacks reference")
    if r.state in (State.ARMED, State.ARM_TIMEOUT, State.EARLY) and (r.valid_bits or r.reference_seen):
        raise ValueError("pre-reference state carries response data")
    if r.state in (State.MEASURING, State.COMPLETE, State.RESPONSE_TIMEOUT) and not r.reference_seen:
        raise ValueError("post-reference state lacks reference")
    if r.valid_bits & ~r.required_mask:
        raise ValueError("unrequested endpoint marked valid")
    if (r.state == State.COMPLETE) != (r.required_mask!=0 and r.valid_bits == r.required_mask):
        raise ValueError("complete state and required endpoints disagree")
    for bit, value in ((1, r.fault_cycles), (2, r.stop_cycles)):
        if r.valid_bits & bit:
            if not 1 <= value <= r.elapsed_cycles:
                raise ValueError("valid observation outside measured interval")
        elif value:
            raise ValueError("invalid endpoint has a nonzero raw count")
    return r
