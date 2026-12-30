"""Numbered capture controller. No retries of commands that change the device.

Journal is the authority after a restart. Every wire intent precedes transmission;
every raw reply precedes validation. An incomplete transaction stays unresolved.
"""
from dataclasses import asdict
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import secrets
import time

from capture_protocol import Command, parse_reply, validate_reply, validate_configuration
from capture_record import State


class Journal:
    def __init__(self, path):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.events = []
        self.poisoned = False
        if self.path.exists():
            for line in self.path.read_text(encoding="utf-8").splitlines():
                event = json.loads(line)  # A torn/corrupt journal fails closed.
                if event["seq"] != len(self.events) + 1:
                    raise ValueError("记录序号损坏；请保留文件，停止发起测试。")
                self.events.append(event)

    def append(self, kind, **data):
        if self.poisoned:
            raise IOError("记录写入曾失败；停止发送命令，请保留文件检查。")
        event = dict(seq=len(self.events) + 1,
                     at=datetime.now(timezone.utc).isoformat(), kind=kind, **data)
        try:
            with self.path.open("a", encoding="utf-8", newline="\n") as stream:
                stream.write(json.dumps(event, ensure_ascii=False) + "\n")
                stream.flush()
                os.fsync(stream.fileno())
        except Exception:
            self.poisoned = True
            raise
        self.events.append(event)
        return event


class ProcessLock:
    """One controller per workstation/journal directory."""
    def __init__(self, path):
        self.file = open(path, "a+b")
        try:
            self.file.seek(0)
            if os.name == "nt":
                import msvcrt
                if not self.file.read(1):
                    self.file.write(b"0")
                    self.file.flush()
                self.file.seek(0)
                msvcrt.locking(self.file.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(self.file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self.file.close()
            raise RuntimeError("采集控制器已打开，请使用原窗口。")

    def close(self):
        self.file.close()


class SerialTransport:
    def __init__(self, port):
        import serial
        self.port = serial.Serial(port=None, baudrate=115200, timeout=0.15, write_timeout=1)
        self.port.dtr = False
        self.port.rts = False
        self.port.port = port
        self.port.open()

    def synchronize(self):
        # LF discards a partial old request. Drain until quiet, with a bound.
        if self.port.write(b"\n") != 1:
            raise IOError("串口同步未完成")
        end = time.monotonic() + 2
        quiet = time.monotonic()
        while time.monotonic() < end:
            if self.port.read(256):
                quiet = time.monotonic()
            elif time.monotonic() - quiet >= 0.3:
                return
        raise TimeoutError("串口持续有数据，请关闭其他串口程序后重连。")

    def write(self, data):
        return self.port.write(data)

    def read_frame(self):
        end = time.monotonic() + 2
        data = bytearray()
        while time.monotonic() < end and len(data) < 512:
            byte = self.port.read(1)
            data.extend(byte)
            if byte == b"\n":
                return bytes(data)
        raise TimeoutError("未收到完整应答；结果未知。请重连并查询原编号，勿重新执行。")

    def close(self):
        self.port.close()


def reply_view(reply):
    record = reply.record
    return dict(session=record.session_id, test_id=record.test_id,
                state=record.state.name, terminal=record.terminal,
                reference_seen=record.reference_seen, valid_bits=record.valid_bits,
                required_mask=record.required_mask,reference_mode=reply.reference_mode,
                reference_name='FAULT_COMMAND_SAMPLED_EDGE' if reply.reference_mode else 'PWM_SAMPLED_EDGE',
                fault_delay_cycles=reply.fault_delay,fault_max_width_cycles=reply.fault_width,
                duplicate_bits=reply.duplicate_bits, cancel_reason=reply.cancel_reason,
                transport_overrun=reply.transport_overrun,
                clock_hz=reply.clock_hz, measurements=record.measurements,
                nominal_ns={key: None if value is None else value * 1e9 / reply.clock_hz
                            for key, value in record.measurements.items()})


class CaptureClient:
    def __init__(self, journal, transport):
        self.journal, self.transport = journal, transport
        self.identified = False
        self.inventory = None
        self.restore()

    def restore(self):
        self.session = 0
        self.session_ready = False
        self.pending = None
        self.latest = None
        self.next_id = 1
        self.armed_commands = {}
        intents, raws = {}, {}
        for event in self.journal.events:
            kind = event["kind"]
            if kind == "intent":
                intents[event["seq"]] = event
                if "command" not in event:
                    continue
                command = Command(**event["command"])
                if command.opcode == "S":
                    self.session = command.session
                    self.session_ready = False
                    self.pending = None
                    self.latest = None
                    self.next_id = 1
                elif command.opcode == "A":
                    self.armed_commands[(command.session,command.test_id)]=command
                    self.pending = (command.session, command.test_id)
                    self.latest = None
                    self.next_id = max(self.next_id, command.test_id + 1)
            elif kind == "raw":
                raws[event["seq"]] = event
            elif kind == "accepted":
                intent = intents[event["intent"]]
                raw_event = raws[event["raw"]]
                if raw_event["intent"] != event["intent"]:
                    raise ValueError("原始应答关联损坏")
                command = Command(**intent["command"])
                reply = validate_reply(bytes.fromhex(raw_event["hex"]), command)
                if reply.capabilities != 127 or reply.transport_overrun:
                    raise ValueError("不可接受的历史应答")
                if command.opcode == "S":
                    self.session_ready = True
                elif command.opcode in "VI":
                    self.session_ready = bool(self.session and reply.record.session_valid and
                                              int(reply.record.session_id, 16) == self.session)
                if command.opcode in "AQCE":
                    validate_configuration(reply,self.armed_commands[(command.session,command.test_id)])
                if command.opcode in "AQCE" and self.pending == (command.session, command.test_id):
                    self.latest = reply
                    if reply.record.terminal:
                        self.pending = None
            elif kind == "lost":
                self.pending = None
                self.session_ready = False
                self.session = 0
                self.latest = None

    def transact(self, command):
        if not self.identified and command.opcode not in "VI":
            raise RuntimeError("请先识别阶段11故障参考固件（!11）。")
        event = self.journal.append("intent", command=asdict(command), wire=command.wire.hex())
        self.restore()  # intent already blocks further allocation even if write fails
        try:
            if self.transport.write(command.wire) != len(command.wire):
                raise IOError("部分发送；结果未知，不重试。")
            raw = self.transport.read_frame()
            raw_event = self.journal.append("raw", intent=event["seq"], hex=raw.hex())
            reply = validate_reply(raw, command)
            if reply.capabilities != 127 or reply.transport_overrun:
                raise ValueError("需阶段11故障参考固件（!11），且回复队列不得溢出。")
            if command.opcode in 'AQCE':
                validate_configuration(reply,self.armed_commands[(command.session,command.test_id)])
            self.journal.append("accepted", intent=event["seq"], raw=raw_event["seq"])
            self.restore()
            return reply
        except Exception:
            self.identified = False  # next operation requires bounded resynchronization
            raise

    def identify(self):
        self.identified = False
        self.transport.synchronize()
        version = self.transact(Command("V"))
        inventory = self.transact(Command("I"))
        if version.clock_hz != inventory.clock_hz:
            raise ValueError("识别期间设备时钟信息变化")
        self.inventory = inventory
        self.identified = True
        return inventory

    def new_session(self):
        if self.pending or (self.session and not self.session_ready):
            raise RuntimeError("还有未解决事务；先查询原编号，或确认结果丢失。")
        inventory = self.identify()
        if inventory.busy:
            raise RuntimeError("设备正在采集，不能更换会话。")
        if self.latest:
            self.query()
        return self.transact(Command("S", secrets.randbits(64) or 1))

    def query(self):
        identity = self.pending or ((self.session, self.latest.record.test_id) if self.latest else None)
        if identity is None:
            raise RuntimeError("尚无测试编号；会话应答未知时先重新识别。")
        return self.transact(Command("Q", *identity))

    def cancel(self):
        if not self.pending:
            raise RuntimeError("没有待处理编号")
        return self.transact(Command("C", *self.pending))

    def close_lost(self):
        # Explicit user action only. Busy records are never discarded.
        inventory = self.identify()
        record = inventory.record
        if inventory.busy:
            raise RuntimeError("设备仍忙；不能归档为丢失。")
        if self.pending and record.result_present and (
                int(record.session_id, 16), record.test_id) == self.pending:
            raise RuntimeError("原结果仍在设备中，请查询原编号。")
        if not self.pending and self.session_ready:
            raise RuntimeError("没有已证实丢失的事务。")
        self.journal.append("lost", pending=self.pending, session=self.session,
                            evidence=reply_view(inventory), note="人工确认，未获得本次有效终态")
        self.restore()

    def legacy(self, wire, pattern):
        if not self.identified:
            raise RuntimeError("请先识别设备")
        intent = self.journal.append("intent", wire=wire.hex())
        try:
            if self.transport.write(wire) != len(wire):
                raise IOError("配置命令部分发送；不重试")
            raw = self.transport.read_frame()
            self.journal.append("raw", intent=intent["seq"], hex=raw.hex())
            match = re.fullmatch(pattern, raw)
            if match is None or match.groups()[-1] != b"0":
                raise ValueError("旧接口应答无效或队列溢出")
            return match.groups()
        except Exception:
            self.identified = False
            raise

    def snapshot(self):
        status = self.legacy(b"Q", rb"R([01]) F([01]) V([01]) L([01]) B([01]) O([01])\r\n")
        config = self.legacy(b"G", rb"G D=([0-9A-F]{8}) S=([0-9A-F]{8}) L=([0-9A-F]{8}) F=([0-9A-F]{8}) O=([01])\r\n")
        stimulus = self.legacy(b"H", rb"H M=([0-9A-F]{8}) P=([0-9A-F]{8}) H=([0-9A-F]{8}) A=([0-9A-F]{8}) G=([0-9A-F]{8}) B=([0-9A-F]{8}) O=([01])\r\n")
        return dict(status=[int(x) for x in status[:5]], internal=[int(x, 16) for x in config[:4]],
                    stimulus=[int(x, 16) for x in stimulus[:6]])

    def configure_stimulus(self, values):
        if self.pending:
            raise RuntimeError("有待处理编号，禁止改配置")
        if len(values) != 6 or any(type(x) is not int for x in values):
            raise ValueError("需要六个整数参数")
        mode, period, high, first, gap, second = values
        if mode not in (1, 2) or not 1 <= high <= period <= 100_000_000 or not all(
                1 <= x <= 100_000_000 for x in (first, gap, second)):
            raise ValueError("模式1/2；各时长1～100000000拍，高电平不超过周期")
        before = self.snapshot()
        if any(before["status"]):
            raise RuntimeError("设备须停止、无锁存及无故障；先在原控制界面停止清除后关闭原界面。")
        # Increase period first if necessary, otherwise decrease high first.
        order = [2, 1, 3, 4, 5, 0] if high <= before["stimulus"][1] else [1, 2, 3, 4, 5, 0]
        for index in order:
            wire = f"P{16 + index:02X}={values[index]:08X}\r\n".encode()
            fields = self.legacy(wire, rb"A([0-9A-F]{2})=([0-9A-F]{8}) E([0-3]) O([01])\r\n")
            if int(fields[0], 16) != 16 + index or int(fields[1], 16) != values[index] or fields[2] != b"0":
                raise ValueError("配置被拒绝；部分参数可能已写入，请重新读回")
        after = self.snapshot()
        if after["stimulus"] != values or after["internal"] != before["internal"] or any(after["status"]):
            raise ValueError("配置读回不一致，请重新识别检查")
        self.journal.append("configuration", snapshot=after)
        return after

    def start(self, arm_timeout, response_timeout, *, required_mask=3, reference_mode=0, fault_delay=0, fault_width=0):
        if self.pending or not self.session_ready:
            raise RuntimeError("先建立会话并处理原编号结果。")
        if self.latest:
            self.query()  # save held Q before any new A can overwrite it
        command = Command("A", self.session, self.next_id, arm_timeout, response_timeout,
                          required_mask,reference_mode,fault_delay,fault_width)
        snapshot = self.snapshot()
        if any(snapshot["status"]):
            raise RuntimeError("设备须停止、无锁存及无故障。")
        if snapshot["stimulus"][0] not in (1, 2) or (snapshot["stimulus"][0] == 1 and not snapshot["stimulus"][2]):
            raise ValueError("先配置有效PWM或双脉冲模式。")
        self.journal.append("test_configuration", session=self.session, test_id=command.test_id,
                            arm_timeout=arm_timeout, response_timeout=response_timeout, snapshot=snapshot,
                            required_mask=required_mask,reference_mode=reference_mode,fault_delay=fault_delay,fault_width=fault_width)
        armed = self.transact(command)
        if armed.record.state != State.ARMED:
            return armed  # timeout/early terminal must never generate stimulus
        return self.transact(Command("E", command.session, command.test_id))

    def wait_terminal(self, stop_event, host_seconds=30):
        end = time.monotonic() + host_seconds
        cancel_sent = False
        while self.pending:
            if stop_event.is_set() and not cancel_sent:
                self.cancel()
                cancel_sent = True
            else:
                self.query()
            if self.pending and time.monotonic() >= end:
                raise TimeoutError("电脑等待结束，编号仍保留；请查询原编号或取消，不会自动重发执行。")
            if self.pending:
                time.sleep(0.1)
        return self.latest


def load_transcript(path):
    """Only decode real RTL exported frames; never synthesize device responses."""
    path = Path(path)
    raw = path.read_bytes().replace(b"\r\r\n", b"\r\n")
    replies = []
    for line in raw.split(b"\r\n"):
        if line.startswith(b"!11 "):
            replies.append((line + b"\r\n", parse_reply(line + b"\r\n")))
    if not replies:
        raise ValueError("文件中没有阶段11 !11原始回复")
    return replies
