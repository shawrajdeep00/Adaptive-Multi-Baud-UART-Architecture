#!/usr/bin/env python3
"""UART V2 coordinated between-packet baud change, no BREAK after startup.

Uses the existing uart_v2_test.py as a library: keep both files together
in /home/shawrajdeep00 on Raspberry Pi.

Protocol:
  RATE_REQUEST (0x42), LEN=1, payload=target code, sent at old baud.
  FPGA ACKs at old baud and switches its timing 150 ms after acceptance.
  Host waits 200 ms after ACK, selects the new baud, then sends
  RATE_CONFIRM (0x56), LEN=1, payload=target code at the new baud.
  FPGA ACKs at new baud. Ordinary DATA and START sequencing is preserved.

This test checks end-to-end sequence continuity and payload contents across
multiple in-session switches. Large-block tests use the same validated
handshake, with expanded host-side count bounds and progress reporting.
The large-block workload has NOT been hardware-verified yet.
"""

import argparse
import time
import sys

from uart_v2_test import (
    Link, train, self_test, pi_payload, RATES,
    START, DATA
)

RATE_REQUEST = 0x42
RATE_CONFIRM = 0x56
RATE_CODE = {rate: i + 1 for i, rate in enumerate(RATES)}


def change_rate(ser, link, pi_seq, old_rate, new_rate):
    """Change rate after the prior phase has fully drained."""
    code = RATE_CODE[new_rate]
    print(f"\nSWITCH REQUEST: {old_rate} -> {new_rate} (code {code})")

    # The FPGA must not be sending a packet or awaiting our ACK. The
    # preceding Link.drain() already ACKs all blocks. Allow the last
    # transmitted ACK time to reach the FPGA before we request switch.
    time.sleep(0.060)

    # The FPGA waits 150 ms before enabling the new period. Use a short
    # response timeout, leaving time for a duplicate request if its ACK
    # is accidentally missed. Stop and recover by BREAK if this fails.
    link.reliable_send(
        RATE_REQUEST, pi_seq, bytes([code]),
        timeout=0.045 if old_rate >= 19200 else 0.075,
        retries=1,
    )
    pi_seq = (pi_seq + 1) & 0xFFFF

    # No extra BREAK / 0x55 is sent. The FPGA changes 150ms after it
    # accepts the request; this delay starts before host sees ACK.
    # Stay silent for a comfortable guard interval.
    time.sleep(0.200)
    ser.baudrate = new_rate
    ser.reset_input_buffer()
    time.sleep(0.012)

    # Confirmation uses the next sequence number, at the NEW speed.
    # A missing ACK can be retried at this rate; the FPGA's duplicate
    # logic should respond without committing twice.
    link.reliable_send(
        RATE_CONFIRM, pi_seq, bytes([code]),
        timeout=0.35, retries=2,
    )
    pi_seq = (pi_seq + 1) & 0xFFFF
    print(f"SWITCH CONFIRMED: {new_rate} baud (no BREAK training)")
    return pi_seq


def run_sequence(ser, rates, blocks, progress_every):
    # Initial auto-baud training remains unchanged.
    train(ser, rates[0])
    print(f"INITIAL TRAIN: {rates[0]} baud, 8O1")
    pi_seq = 0
    link = None
    total_pi = 0
    total_fpga = 0
    started = time.monotonic()

    for phase, rate in enumerate(rates):
        if phase:
            pi_seq = change_rate(
                ser, link, pi_seq, rates[phase - 1], rate
            )

        # A START begins a new batch of FPGA-generated blocks. FPGA
        # DATA sequence restarts at 0 per batch (existing V2 behavior),
        # whereas Pi packet sequence continues across EVERY switch.
        link = Link(ser, blocks, "none")
        link.reliable_send(START, pi_seq, blocks.to_bytes(2, "big"))
        pi_seq = (pi_seq + 1) & 0xFFFF

        for i in range(blocks):
            link.reliable_send(DATA, pi_seq, pi_payload(i))
            pi_seq = (pi_seq + 1) & 0xFFFF

            # Progress feedback for long tests; no change to the protocol.
            if progress_every and (i + 1) % progress_every == 0:
                print(
                    f"PROGRESS phase {phase + 1}/{len(rates)} "
                    f"({rate} baud): Pi packets={i + 1}/{blocks}, "
                    f"FPGA packets={link.next_fpga}/{blocks}, "
                    f"Pi retries={link.host_retries}, "
                    f"FPGA duplicates={link.fpga_duplicates}",
                    flush=True,
                )

        # Link verifies every FPGA payload by sequence/content before ACK.
        link.drain(timeout=2.0)

        if link.next_fpga != blocks:
            raise RuntimeError(
                f"FPGA delivery gap in phase {phase + 1}: "
                f"{link.next_fpga}/{blocks}"
            )
        if link.host_retries:
            print(f"NOTE: {link.host_retries} host retries in phase {phase + 1}")

        total_pi += blocks
        total_fpga += link.next_fpga
        print(
            f"PASS phase {phase + 1}/{len(rates)}: {rate} baud | "
            f"Pi->FPGA={blocks}/{blocks} | "
            f"FPGA->Pi={link.next_fpga}/{blocks} | "
            f"host_retries={link.host_retries} | "
            f"FPGA_duplicates={link.fpga_duplicates}"
        )

    print(
        f"\nPASS: IN-SESSION SWITCHING: {len(rates)-1} rate changes | "
        f"Pi blocks={total_pi} | FPGA blocks={total_fpga} | "
        f"next Pi sequence={pi_seq} | elapsed={time.monotonic()-started:.3f}s"
    )
    print("No BREAK training was used between rate changes.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default="/dev/serial0")
    parser.add_argument("--rates", default="9600,38400,115200,230400")
    parser.add_argument("--blocks", type=int, default=5000)
    parser.add_argument("--progress-every", type=int, default=500,
                        help="print progress after every N Pi DATA blocks (0 disables)")
    args = parser.parse_args()

    self_test()
    try:
        rates = [int(x.strip()) for x in args.rates.split(",")]
    except ValueError as exc:
        parser.error(f"Invalid --rates list: {exc}")
    if not rates or any(x not in RATES for x in rates):
        parser.error(f"Rates must be from {RATES}")
    if not (1 <= args.blocks <= 60000):
        parser.error("--blocks must be between 1 and 60000 (16-bit START count)")
    if args.progress_every < 0:
        parser.error("--progress-every must be >= 0")
    # Keep sequence numbers within a single 16-bit cycle; wrapping over
    # 65535 is untested with rate-change commands and duplicate handling.
    transactions = len(rates) * (args.blocks + 1) + 2 * (len(rates) - 1)
    if transactions > 65000:
        parser.error(
            f"Too many combined packets for one run ({transactions}); "
            "choose fewer blocks or fewer baud phases"
        )

    print("Requested rate sequence:", " -> ".join(map(str, rates)))
    try:
        import serial
    except ImportError as exc:
        raise SystemExit("Install pyserial on the Pi: python3 -m pip install pyserial") from exc
    with serial.Serial(
        args.port, rates[0],
        bytesize=serial.EIGHTBITS,
        parity=serial.PARITY_ODD,
        stopbits=serial.STOPBITS_ONE,
        timeout=0.01,
        write_timeout=2,
        xonxoff=False,
        rtscts=False,
        dsrdtr=False,
    ) as ser:
        try:
            run_sequence(ser, rates, args.blocks, args.progress_every)
        except Exception:
            print(
                "\nRATE SWITCH NOT VERIFIED. Do not send further DATA. "
                "Reprogram or retrain with the original V2 test script, "
                "then inspect the Vivado ILA.",
                file=sys.stderr,
            )
            raise


if __name__ == "__main__":
    main()
