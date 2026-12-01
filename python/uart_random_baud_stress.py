#!/usr/bin/env python3
"""Randomized, coordinated in-session UART baud-switch endurance test.

This script extends the *already installed* UART V2 Pi test library. It does
NOT switch in the middle of UART frames. At random packet-batch boundaries,
the Pi requests a new rate at the old rate; the FPGA ACKs the request, both
change speed during a guarded quiet interval, and the Pi confirms the new
rate. No BREAK / 0x55 training takes place between batches.

Dependencies (both on Raspberry Pi in the same folder):
  uart_v2_test.py
  pyserial

Examples:
  python3 uart_random_baud_stress.py --plan --total-blocks 120 --min-batch 10 --max-batch 25
  python3 uart_random_baud_stress.py --total-blocks 120 --min-batch 10 --max-batch 25
  python3 uart_random_baud_stress.py --total-blocks 20000 --min-batch 300 --max-batch 900

Every phase sends N Pi DATA blocks and verifies N FPGA-generated DATA blocks.
A complete session maintains monotonically increasing Pi packet sequence
numbers, while each FPGA producer batch starts at sequence 0, as in V2.
The 16-bit packet sequence is NOT permitted to wrap in this test.
"""

import argparse
import random
import sys
import time
from typing import List, Tuple

from uart_v2_test import Link, train, self_test, pi_payload, RATES, START, DATA

RATE_REQUEST = 0x42
RATE_CONFIRM = 0x56
RATE_CODE = {rate: i + 1 for i, rate in enumerate(RATES)}


def make_schedule(total: int, low: int, high: int, first_rate: int,
                  seed: int) -> List[Tuple[int, int]]:
    """Produce a deterministic random test plan; cover all rates if possible."""
    rng = random.Random(seed)
    unvisited = [r for r in RATES if r != first_rate]
    rng.shuffle(unvisited)

    phases = []
    rate = first_rate
    left = total

    while left:
        max_now = min(high, left)
        if left <= low:
            count = left
        else:
            # Avoid a final undersized batch whenever possible.
            options = [n for n in range(low, max_now + 1)
                       if left - n == 0 or left - n >= low]
            count = rng.choice(options) if options else max_now

        phases.append((rate, count))
        left -= count
        if left:
            if unvisited:
                rate = unvisited.pop()
            else:
                rate = rng.choice([r for r in RATES if r != rate])

    return phases


def change_rate(ser, link: Link, pi_seq: int,
                old_rate: int, new_rate: int) -> int:
    """Use exactly the existing coordinated RATE_REQUEST/CONFIRM handshake."""
    code = RATE_CODE[new_rate]
    print(f"SWITCH REQUEST: {old_rate} -> {new_rate} (code {code})", flush=True)

    # The preceding phase has drained/ACKed all FPGA DATA. Give that final
    # ACK time to reach the FPGA, making it eligible to accept RATE_REQUEST.
    time.sleep(0.060)
    link.reliable_send(
        RATE_REQUEST, pi_seq, bytes([code]),
        timeout=0.045 if old_rate >= 19200 else 0.075,
        retries=1,
    )
    pi_seq += 1

    # FPGA guard is 150 ms from accepting RATE_REQUEST; host waits 200 ms
    # after receiving its ACK. No BREAK or 0x55 in this transition.
    time.sleep(0.200)
    ser.baudrate = new_rate
    ser.reset_input_buffer()
    time.sleep(0.012)

    link.reliable_send(
        RATE_CONFIRM, pi_seq, bytes([code]),
        timeout=0.35, retries=2,
    )
    pi_seq += 1
    print(f"SWITCH CONFIRMED: {new_rate} baud (no BREAK training)", flush=True)
    return pi_seq


def run_sequence(ser, phases: List[Tuple[int, int]], progress_every: int):
    start_rate = phases[0][0]
    train(ser, start_rate)
    print(f"INITIAL TRAIN: {start_rate} baud, 8O1", flush=True)
    pi_seq = 0
    prev_link = None
    delivered_pi = 0
    delivered_fpga = 0
    total_host_retries = 0
    total_fpga_duplicates = 0
    started = time.monotonic()

    for index, (rate, blocks) in enumerate(phases, start=1):
        if index > 1:
            previous_rate = phases[index - 2][0]
            pi_seq = change_rate(ser, prev_link, pi_seq, previous_rate, rate)

        # A fresh START is necessary to create a new batch of FPGA-generated
        # four-byte blocks; otherwise old producer index and host expectation
        # would not match. Pi sequence remains continuous across all phases.
        link = Link(ser, blocks, "none")
        link.reliable_send(START, pi_seq, blocks.to_bytes(2, "big"))
        pi_seq += 1

        for i in range(blocks):
            link.reliable_send(DATA, pi_seq, pi_payload(i))
            pi_seq += 1
            if progress_every and (i + 1) % progress_every == 0:
                print(f"PROGRESS phase {index}/{len(phases)} "
                      f"rate={rate} Pi={i+1}/{blocks} "
                      f"FPGA={link.next_fpga}/{blocks} "
                      f"retries={link.host_retries} "
                      f"duplicates={link.fpga_duplicates}", flush=True)

        link.drain(timeout=2.0)
        if link.next_fpga != blocks:
            raise RuntimeError(f"Phase {index}: missing FPGA DATA "
                               f"{link.next_fpga}/{blocks}")

        delivered_pi += blocks
        delivered_fpga += link.next_fpga
        total_host_retries += link.host_retries
        total_fpga_duplicates += link.fpga_duplicates
        print(f"PASS phase {index}/{len(phases)}: {rate} baud | "
              f"Pi->FPGA={blocks}/{blocks} | "
              f"FPGA->Pi={link.next_fpga}/{blocks} | "
              f"host_retries={link.host_retries} | "
              f"FPGA_duplicates={link.fpga_duplicates}", flush=True)
        prev_link = link

    print(f"\nPASS: RANDOMIZED IN-SESSION BAUD SWITCHING: "
          f"{len(phases)-1} switches | Pi blocks={delivered_pi} | "
          f"FPGA blocks={delivered_fpga} | "
          f"host_retries={total_host_retries} | "
          f"FPGA_duplicates={total_fpga_duplicates} | "
          f"next Pi sequence={pi_seq} | "
          f"elapsed={time.monotonic()-started:.3f}s", flush=True)
    print("No BREAK training was used between rate changes.", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--port", default="/dev/serial0")
    ap.add_argument("--total-blocks", type=int, default=20000,
                    help="total four-byte blocks in each direction over all phases")
    ap.add_argument("--min-batch", type=int, default=300,
                    help="minimum blocks at each rate before switching")
    ap.add_argument("--max-batch", type=int, default=900,
                    help="maximum blocks at each rate before switching")
    ap.add_argument("--start-rate", type=int, default=9600, choices=RATES)
    ap.add_argument("--seed", type=int, default=20261129,
                    help="repeatable random schedule; change seed for new pattern")
    ap.add_argument("--progress-every", type=int, default=500)
    ap.add_argument("--plan", action="store_true",
                    help="print the schedule without opening UART or sending data")
    args = ap.parse_args()

    if args.total_blocks < 1:
        ap.error("--total-blocks must be >= 1")
    if args.min_batch < 1 or args.max_batch < args.min_batch:
        ap.error("require 1 <= --min-batch <= --max-batch")
    if args.max_batch > 60000:
        ap.error("--max-batch must be <= 60000 for 16-bit START count")
    if args.progress_every < 0:
        ap.error("--progress-every must be >= 0")

    phases = make_schedule(args.total_blocks, args.min_batch,
                           args.max_batch, args.start_rate, args.seed)
    # Each phase has one START and N DATA, and each between-phase switch
    # contributes one RATE_REQUEST and one RATE_CONFIRM.
    packets = args.total_blocks + len(phases) + 2 * (len(phases) - 1)
    if packets > 65000:
        ap.error(f"planned Pi packet sequence count {packets} exceeds safe "
                 "65,000-packet single-session bound; reduce workload")

    self_test()
    print(f"RANDOM PLAN | seed={args.seed} | total={args.total_blocks} "
          f"blocks/direction | phases={len(phases)} | "
          f"switches={len(phases)-1} | expected Pi transactions={packets}")
    for i, (rate, count) in enumerate(phases, 1):
        print(f"  {i:02d}: {rate:6d} baud | {count:5d} blocks")
    if args.plan:
        print("PLAN ONLY: no serial port opened, no FPGA traffic sent.")
        return

    try:
        import serial
    except ImportError as exc:
        raise SystemExit("pyserial missing: python3 -m pip install pyserial") from exc

    with serial.Serial(
        args.port, phases[0][0],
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
            run_sequence(ser, phases, args.progress_every)
        except Exception:
            print("\nTEST FAILED / SWITCH NOT VERIFIED. Stop traffic and "
                  "press BTNC on Basys 3 before restarting a new session. "
                  "Previous FPGA bitstream remains unchanged.",
                  file=sys.stderr, flush=True)
            raise


if __name__ == "__main__":
    main()
