# Adaptive Multi-Baud UART Architecture

**FPGA-based reliable bidirectional serial communication | VHDL · Artix-7 · Raspberry Pi 4B**

This project implements a custom UART communication link on the Digilent Basys 3 FPGA. The objective was to develop a serial interface from the physical layer upward, then verify its reliability and ability to negotiate different operating speeds on real hardware. A Raspberry Pi acts as the host and automated test platform.

The final implementation supports six baud rates, automatic initial baud detection, odd-parity framing, CRC-protected packets, bidirectional stop-and-wait transactions, retransmission, duplicate suppression, a bounded producer FIFO, and coordinated changes of baud rate between packet batches without restarting the session.

## Research paper

[**Read the complete research paper (PDF, 28 pages)**](Adaptive_Multi_Baud_UART_Research_Report_Conclusion_References.pdf)

The paper documents the UART architecture, design development, hardware verification, fault injection, timing analysis, randomized baud switching and final conclusions, with references.

## Key hardware results

| Experiment | Blocks per direction | Baud transitions | Elapsed | Result |
|---|---:|---:|---:|---|
| Fixed rate sequence (100 per rate) | 400 | 3 | 8.936 s | PASS |
| Fixed rate sequence (1,000 per rate) | 4,000 | 3 | 80.992 s | PASS |
| Fixed rate endurance (10,000 per rate) | 40,000 | 3 | 801.128 s | PASS |
| Randomized switching (short) | 120 | 7 | 4.492 s | PASS |
| Randomized switching (endurance) | 40,000 | 45 | 740.968 s | PASS |

The final randomized run covered 46 batches with varying sizes and used all six supported rates. The host reported zero retries and zero FPGA duplicates and verified all FPGA-generated payloads. The Pi received valid acknowledgments for its application blocks. No BREAK retraining took place between the 45 transitions. Its final Pi transaction sequence, 40,136, is consistent with 40,000 DATA transactions, 46 START commands and 90 rate-control commands. The FPGA producer sequence restarts at each START; the Pi transaction sequence is continuous. These measurements describe the tested workload, not a proof of universal lossless operation.

![Randomized endurance result](results/randomized-long-summary.png)

## System architecture

```mermaid
flowchart LR
    PI[Raspberry Pi 4B / Python host] <-->|3.3 V UART TX/RX| PHY[Runtime UART PHY / 8O1]
    PI -->|Initial BREAK + 0x55| AB[Auto-baud detector]
    AB -->|Initial bit clocks| SW[Baud-switch controller]
    SW -->|Active bit clocks| PHY
    PHY <-->|Bytes| PE[Packet engine / CRC-16 / ACK-NACK]
    PE <-->|Payload and dequeue control| FIFO[Four-entry FPGA producer FIFO]
    PE --> OBS[LEDs and ILA]
    FIFO -.-> OBS
    PE -->|RATE_REQUEST / RATE_CONFIRM| SW
```

The 100 MHz system clock drives all RTL. A two-flop synchronizer samples incoming UART data. The initial detector recognizes a BREAK of at least 5 ms followed by the alternating training byte `0x55`; it selects one of six nominal bit periods with a ±3% interval tolerance. The runtime 8O1 receiver uses three majority-voted samples around the bit centre (spaced at approximately one sixteenth of a bit period), checks odd parity and the stop bit, and passes valid bytes to the packet engine. The original development experiments also include a fixed-rate UART and buffered echo.

| Code | Baud | Nominal clocks/bit at 100 MHz |
|---:|---:|---:|
| 1 | 9600 | 10417 |
| 2 | 19200 | 5208 |
| 3 | 38400 | 2604 |
| 4 | 57600 | 1736 |
| 5 | 115200 | 868 |
| 6 | 230400 | 434 |

### Packet protocol

```
A5 | TYPE | SEQ_H | SEQ_L | LEN | PAYLOAD (0–32 bytes) | CRC_H | CRC_L
```

CRC-16/IBM-3740 uses polynomial `0x1021`, initial value `0xFFFF`, and covers TYPE through the payload (not the start-of-frame byte). The standard check value for `123456789` is `0x29B1`. Sequence numbers are 16 bits, big-endian. The FPGA generates four-byte application blocks and holds at most four blocks in its producer FIFO; one FPGA DATA packet is outstanding at a time.

| Type | Hex | Role |
|---|---|---|
| DATA | 44 | Application payload |
| START | 53 | Request a batch of FPGA-generated blocks (two-byte count) |
| ACK | 06 | Positive acknowledgment |
| NACK | 15 | Negative acknowledgment |
| RATE_REQUEST | 42 | Request one supported rate code |
| RATE_CONFIRM | 56 | Confirm that rate at the new speed |

The receiver compares sequence numbers and payloads to reject unexpected transactions and acknowledge valid duplicates without re-committing data. CRC failure, missing ACK and NACK trigger controlled recovery; the default FPGA ACK timeout is 250 ms with a bounded retry count. UART framing/parity and packet CRC errors are observable through flags and the error LED.

### Negotiated rate change

```mermaid
sequenceDiagram
    participant P as Raspberry Pi
    participant F as FPGA
    Note over P,F: Initial BREAK + 0x55 only at startup
    P->>F: DATA / START at old baud
    F-->>P: ACK and FPGA DATA
    P->>F: Finish outstanding ACKs
    P->>F: RATE_REQUEST (old baud)
    F-->>P: ACK (old baud)
    Note over F: 150 ms FPGA guard, then apply new divider
    Note over P: Wait 200 ms after ACK, change port baud
    P->>F: RATE_CONFIRM (new baud)
    F-->>P: ACK (new baud)
    P->>F: Next START and DATA
```

The FPGA only accepts the rate-change request when the current producer batch is drained and there is no outstanding FPGA packet or control transmission. The host stops sending new data during the guard interval. The FPGA waits for confirmation with a two-second default timeout and restores the previous timing on expiry; full recovery from all possible lost switch-control messages has not been demonstrated. The design is intentionally **not** a receiver for arbitrary, unannounced mid-character or mid-packet baud changes.

## Repository layout

```text
rtl/          Active adaptive UART RTL (four modules)
constraints/  Original Basys 3 XDC, including the existing ILA setup
simulation/   Active smoke and negotiated-rate testbenches
python/       Host protocol, fault injection, fixed and random stress scripts
scripts/      Portable Vivado project creation Tcl
legacy/       Earlier UART development RTL and testbenches
results/      Selected simulation, timing and hardware screenshots
```

| Active module | Responsibility |
|---|---|
| `uart_autobaud.vhd` | RX synchronizer and initial training/rate acquisition |
| `uart_runtime_8o1.vhd` | Runtime bit-period UART RX/TX, majority voting, parity and framing |
| `uart_bidir_engine.vhd` | Parser, CRC, sequence management, FIFO, retries and rate controls |
| `basys3_uart_v2_top.vhd` | Basys 3 pin interface, rate-switch controller, active divider and debug signals |

The filenames retain the tested Vivado entity names; the project itself is presented as one integrated design. Earlier development modules are kept for reference, not included in the active build. Generated run databases and caches are deliberately excluded.

## Hardware setup

| Basys 3 | Raspberry Pi 4B |
|---|---|
| PMOD JA1 / J1 (RX) | GPIO14 / physical pin 8 (TX) |
| PMOD JA2 / L2 (TX) | GPIO15 / physical pin 10 (RX) |
| GND | GND (e.g. physical pin 6) |

Both endpoints use 3.3 V logic; connect a common ground, not RS-232 voltage levels. Basys 3 clock W5 is 100 MHz and BTNC U18 is the session reset. Use the existing XDC for all exact pins. Enable the Pi hardware UART, disable the serial console on that port, and use `/dev/serial0` configured for 8O1. Do not connect external power pins between the two separately powered boards.

## Vivado build and simulation

Tested environment: Vivado 2025.2, Basys 3 `xc7a35tcpg236-1`. From Vivado Tcl Console, use `source /absolute/path/to/repo/scripts/create_project.tcl` to recreate a project in `build/`. The Tcl helper is newly prepared for portability and has not been executed in Vivado here. Alternatively create the project manually and add the four files in `rtl/`, the XDC and the two simulation files. Set simulation sources to VHDL 2008. Select `basys3_uart_v2_top` as design top and `tb_uart_rate_switch` as simulation top. Run behavioral simulation, synthesis, implementation and bitstream generation. Program the FPGA with the generated bitstream and matching debug-probes file. If Vivado reports an unresolved ILA net, review the debug-net connections in the original XDC rather than altering the physical pin assignments.

![Rate-switch simulation](results/rate-switch-simulation.png)

The simulation trace shows the host bit time changing from 8681 ns to 4340 ns, all six expected ACK flags asserted, two FPGA batches observed, and no error LED assertion. The later implementation timing report shows WNS +1.098 ns, WHS +0.043 ns and zero failing endpoints for the specified constraints.

![Post-route timing summary](results/implementation-timing.png)

## Raspberry Pi tests

Install PySerial using your preferred Python environment (for Raspberry Pi OS, `sudo apt install python3-serial` is also an option). Keep all four scripts in the same directory. Press BTNC before starting a fresh independent test. Initial training occurs once per session.

```bash
cd python
python3 uart_v2_test.py --self-test
python3 uart_v2_test.py --baud 115200 --blocks 12
python3 uart_v2_test.py --all-bauds --blocks 3
python3 uart_rate_switch_test.py --rates 115200,230400 --blocks 3
python3 uart_long_stress_READY_v2.py --rates 9600,38400,115200,230400 --blocks 10000
python3 uart_random_baud_stress.py --total-blocks 120 --min-batch 10 --max-batch 25
python3 uart_random_baud_stress.py --total-blocks 40000 --min-batch 400 --max-batch 1500 --progress-every 500
```

The randomized script defaults to seed `20261129`; `--plan` generates the deterministic schedule without opening a UART. The long scripts cap transaction counts below 16-bit sequence wrap. Expected output for the final test is a 45-switch PASS summary with 40,000 blocks per direction. The four scripts are recovered from the project development records; they are not rewritten substitutes.

![Fixed-sequence endurance result](results/fixed-long-summary.png)

![Short randomized test](results/randomized-short-test.png)

## Reliability and fault injection

The underlying packet engine was tested with an intentionally corrupted payload (old CRC), a discarded ACK from the FPGA, a withheld host ACK, and a host NACK. The expected behavior was observed in the earlier hardware runs: reject corruption, retry unacknowledged packets, recognize duplicates, and complete delivery. For example:

```bash
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault pi-crc
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault lost-pi-ack
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault lost-fpga-ack
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault fpga-nack
```

![CRC recovery](results/crc-recovery.png)

Additional recovery screenshots are in [`results/`](results/). These experiments are distinct from the final clean randomized rate-switch test; they do not establish fault-tolerant baud negotiation under all possible control-message losses.

## Debugging and limitations

The original ILA captures packet state, counters, RX/TX, errors, and the initial baud detector output. To observe negotiated timing internally, add `active_baud_code` and `active_bit_clocks` to the ILA and rebuild; they were marked for debug but not part of the final captured probe set. The host logs demonstrate the actual successful in-session switches. The UART has no separate clock, so unannounced changes during a physical frame are outside the verified operating model. Stop-and-wait transactions also limit application goodput compared with the raw line rate. The report includes a NASA Fault Tree Handbook-based fault analysis and discusses these limitations.

## Author and context

Rajdeep Shaw — FPGA and embedded systems project, Fachhochschule Dortmund. Development and hardware experiments performed in November 2026.
