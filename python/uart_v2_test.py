#!/usr/bin/env python3
"""Basys3 <-> Raspberry Pi adaptive reliable UART V2 test.

UART: /dev/serial0, 8O1, selectable baud rate.
Training: BREAK 30ms, release, send 0x55.
Packet: A5 TYPE SEQ_H SEQ_L LEN PAYLOAD CRC_H CRC_L
CRC-16/IBM-3740.
"""

import argparse
import time
from dataclasses import dataclass

RATES = (9600, 19200, 38400, 57600, 115200, 230400)

DATA = 0x44
START = 0x53
ACK = 0x06
NACK = 0x15
SOF = 0xA5


def crc16(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ (0x1021 if crc & 0x8000 else 0)) & 0xFFFF
    return crc


def encode(typ: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > 32:
        raise ValueError("max payload = 32 bytes")
    core = bytes([typ, (seq >> 8) & 255, seq & 255, len(payload)]) + payload
    return bytes([SOF]) + core + crc16(core).to_bytes(2, "big")


def pi_payload(seq: int) -> bytes:
    lo = seq & 255
    return bytes([(seq >> 8) & 255, lo, lo ^ 0x5A, (lo + 0x17) & 255])


def fpga_payload(seq: int) -> bytes:
    lo = seq & 255
    return bytes([(seq >> 8) & 255, lo, lo ^ 0xA5, (lo + 0x3C) & 255])


@dataclass
class Frame:
    typ: int
    seq: int
    payload: bytes
    valid: bool


class Decoder:
    def __init__(self):
        self.buf = bytearray()

    def feed(self, chunk: bytes):
        self.buf.extend(chunk)
        while self.buf:
            if self.buf[0] != SOF:
                self.buf.pop(0)
                continue
            if len(self.buf) < 5:
                return None
            length = self.buf[4]
            if length > 32:
                self.buf.pop(0)
                continue
            size = 7 + length
            if len(self.buf) < size:
                return None
            raw = bytes(self.buf[:size])
            del self.buf[:size]
            typ = raw[1]
            seq = (raw[2] << 8) | raw[3]
            body = raw[5:-2]
            valid = crc16(raw[1:-2]) == int.from_bytes(raw[-2:], "big")
            return Frame(typ, seq, body, valid)
        return None


class Link:
    def __init__(self, ser, blocks, fault):
        self.ser = ser
        self.blocks = blocks
        self.fault = fault
        self.decoder = Decoder()
        self.next_fpga = 0
        self.fpga_duplicates = 0
        self.host_retries = 0
        self.injected = False
        self.start_time = time.monotonic()
        self.received_fpga = 0

    def write(self, typ, seq, payload=b""):
        raw = encode(typ, seq, payload)
        self.ser.write(raw)
        self.ser.flush()

    def read_frame(self, deadline):
        while time.monotonic() < deadline:
            packet = self.decoder.feed(b"")
            if packet:
                return packet
            data = self.ser.read(1)
            if data:
                packet = self.decoder.feed(data)
                if packet:
                    return packet
        return None

    def handle_fpga(self, packet):
        if packet.typ != DATA:
            return
        if not packet.valid:
            self.write(NACK, packet.seq)
            return
        if packet.seq == self.next_fpga:
            if packet.payload != fpga_payload(packet.seq):
                raise RuntimeError(
                    f"FPGA seq {packet.seq}: content mismatch {packet.payload.hex()}"
                )
            self.next_fpga += 1
            self.received_fpga += len(packet.payload)
            if not self.injected and self.fault == "lost-fpga-ack":
                print(f"INJECT: withhold host ACK for FPGA seq {packet.seq}")
                self.injected = True
                return
            if not self.injected and self.fault == "fpga-nack":
                print(f"INJECT: host NACK for FPGA seq {packet.seq}")
                self.injected = True
                return self.write(NACK, packet.seq)
            self.write(ACK, packet.seq)
        elif packet.seq == ((self.next_fpga - 1) & 65535):
            self.fpga_duplicates += 1
            if packet.payload != fpga_payload(packet.seq):
                raise RuntimeError("Duplicate FPGA packet content changed")
            self.write(ACK, packet.seq)
        else:
            self.write(NACK, packet.seq)
            raise RuntimeError(
                f"FPGA sequence gap: wanted {self.next_fpga}, got {packet.seq}"
            )

    def reliable_send(self, typ, seq, payload, timeout=1.0, retries=5):
        for attempt in range(retries + 1):
            raw = encode(typ, seq, payload)
            if (self.fault == "pi-crc" and typ == DATA and
                    not self.injected and attempt == 0):
                raw = bytearray(raw)
                raw[5] ^= 1
                raw = bytes(raw)
                self.injected = True
                print(f"INJECT: corrupt first Pi DATA payload, seq {seq}")
            self.ser.write(raw)
            self.ser.flush()
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                p = self.read_frame(deadline)
                if p is None:
                    break
                if p.typ == DATA:
                    self.handle_fpga(p)
                    continue
                if not p.valid or p.seq != seq:
                    continue
                if p.typ == ACK:
                    if (self.fault == "lost-pi-ack" and typ == DATA
                            and not self.injected):
                        print(f"INJECT: discard FPGA ACK of Pi seq {seq}")
                        self.injected = True
                        continue
                    return attempt + 1
                if p.typ == NACK:
                    print(f"NACK from FPGA for Pi seq {seq}; retrying")
                    break
            if attempt < retries:
                self.host_retries += 1
        raise RuntimeError(
            f"Pi transmission failed seq={seq}, after {retries + 1} attempts"
        )

    def drain(self, timeout=1.2):
        deadline = time.monotonic() + timeout
        while (self.next_fpga < self.blocks or
               (self.fault in ("lost-fpga-ack", "fpga-nack") and
                self.fpga_duplicates == 0)):
            p = self.read_frame(deadline)
            if p is None:
                raise RuntimeError(
                    f"Missing FPGA packets: {self.next_fpga}/{self.blocks}"
                )
            if p.typ == DATA:
                self.handle_fpga(p)
            deadline = time.monotonic() + timeout


def train(ser, rate):
    ser.baudrate = rate
    ser.reset_input_buffer()
    ser.reset_output_buffer()
    ser.break_condition = True
    try:
        time.sleep(0.030)
    finally:
        ser.break_condition = False
    time.sleep(0.020)
    ser.write(b"\x55")
    ser.flush()
    time.sleep(0.020)
    ser.reset_input_buffer()


def self_test():
    assert crc16(b"123456789") == 0x29B1
    test_cases = [
        (DATA, 3, b"\xA5\x00\x34"),
        (START, 0, b"\x00\x08"),
        (ACK, 65535, b"")
    ]
    for typ, seq, payload in test_cases:
        d = Decoder()
        result = None
        for byte in encode(typ, seq, payload):
            result = d.feed(bytes([byte])) or result
        assert result is not None
        assert result.valid
        assert (result.typ, result.seq, result.payload) == (typ, seq, payload)
    print("PASS: Python CRC-16/IBM-3740 and frame/parser self-test")


def test_session(ser, baud, blocks, fault):
    train(ser, baud)
    print(f"\nTRAIN: {baud} baud, 8O1; {blocks} blocks per direction")
    link = Link(ser, blocks, fault)
    link.reliable_send(START, 0, blocks.to_bytes(2, "big"))
    for i in range(blocks):
        seq = (i + 1) & 65535
        link.reliable_send(DATA, seq, pi_payload(i))
    link.drain()
    elapsed = time.monotonic() - link.start_time
    print(
        f"PASS: baud={baud} | Pi->FPGA={blocks}/{blocks} | "
        f"FPGA->Pi={link.next_fpga}/{blocks}"
    )
    print(
        "Throughput (application bytes, one direction): "
        f"{4*blocks/elapsed:.1f} B/s"
    )
    print(
        f"Elapsed={elapsed:.3f}s | Pi retries={link.host_retries} | "
        f"FPGA duplicates={link.fpga_duplicates}"
    )
    if fault == "lost-fpga-ack" and link.fpga_duplicates == 0:
        raise RuntimeError("Expected FPGA retransmission was NOT observed")
    if fault != "none" and not link.injected:
        raise RuntimeError(f"Requested fault {fault} was not exercised")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--port", default="/dev/serial0")
    p.add_argument("--baud", type=int, choices=RATES, default=115200)
    p.add_argument("--all-bauds", action="store_true")
    p.add_argument("--blocks", type=int, default=12)
    p.add_argument("--fault", default="none", choices=(
        "none", "pi-crc", "lost-pi-ack", "lost-fpga-ack", "fpga-nack"
    ))
    p.add_argument("--self-test", action="store_true")
    args = p.parse_args()
    self_test()
    if args.self_test:
        return
    if not 1 <= args.blocks <= 65535:
        p.error("--blocks must be 1..65535")
    import serial
    rates = RATES if args.all_bauds else (args.baud,)
    with serial.Serial(
        args.port, rates[0], bytesize=serial.EIGHTBITS,
        parity=serial.PARITY_ODD, stopbits=serial.STOPBITS_ONE,
        timeout=0.01, write_timeout=2,
        xonxoff=False, rtscts=False, dsrdtr=False
    ) as ser:
        for rate in rates:
            test_session(ser, rate, args.blocks, args.fault)
    print(f"\nPASS: {len(rates)} full-duplex session(s)")


if __name__ == "__main__":
    main()
