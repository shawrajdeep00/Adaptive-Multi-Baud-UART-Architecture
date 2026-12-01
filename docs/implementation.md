# Implementation notes

## UART physical layer

The design runs on the Basys 3's 100 MHz clock. At startup, a two-flop RX synchronizer and the auto-baud detector measure transitions after a BREAK (at least 5 ms) and a training byte of `0x55`. The detector selects a nominal bit period from the following table, using a ±3% interval tolerance.

| Rate code | Baud | Clock cycles per bit |
| ---: | ---: | ---: |
| 1 | 9600 | 10417 |
| 2 | 19200 | 5208 |
| 3 | 38400 | 2604 |
| 4 | 57600 | 1736 |
| 5 | 115200 | 868 |
| 6 | 230400 | 434 |

The runtime receiver uses 8O1 framing: eight data bits, odd parity and one stop bit. It takes three samples around the centre of each bit, with offsets of approximately one sixteenth of the bit period. Majority voting determines the bit value. Invalid parity or stop bits raise error flags rather than producing a valid received byte.

| RTL file | Function |
| --- | --- |
| [uart_autobaud.vhd](../rtl/uart_autobaud.vhd) | Initial baud acquisition and RX synchronization |
| [uart_runtime_8o1.vhd](../rtl/uart_runtime_8o1.vhd) | Runtime UART receiver and transmitter |
| [uart_bidir_engine.vhd](../rtl/uart_bidir_engine.vhd) | Packet parser, CRC, queue, sequence numbers and retransmission |
| [basys3_uart_v2_top.vhd](../rtl/basys3_uart_v2_top.vhd) | Board interface, baud-switch state machine and debug signals |

## Packet format

```text
A5 | TYPE | SEQ_H | SEQ_L | LEN | PAYLOAD | CRC_H | CRC_L
```

The payload length is 0–32 bytes. CRC-16/IBM-3740 covers TYPE through the payload, excluding the start-of-frame byte. Polynomial: `0x1021`; initial value: `0xFFFF`; check value for `123456789`: `0x29B1`. Sequence numbers are unsigned 16-bit values in big-endian order.

| Type | Hex | Purpose |
| --- | --- | --- |
| DATA | 44 | Application data |
| START | 53 | Request an FPGA batch (two-byte block count) |
| ACK | 06 | Acknowledge a packet |
| NACK | 15 | Reject a packet |
| RATE_REQUEST | 42 | Request a new rate code |
| RATE_CONFIRM | 56 | Confirm the new rate |

The FPGA produces four-byte blocks in a four-entry FIFO. One FPGA DATA packet is outstanding at a time. The receiver tracks the expected Pi sequence and retains the previous accepted packet to recognize duplicates. The default FPGA ACK timeout is 250 ms, with a maximum of five retries. CRC errors, negative acknowledgements and lost acknowledgements are handled by the packet engine.

## Changing baud during a session

```mermaid
sequenceDiagram
    participant P as Raspberry Pi
    participant F as FPGA
    Note over P,F: Complete the current batch
    P->>F: RATE_REQUEST at old baud
    F-->>P: ACK at old baud
    Note over F: 150 ms guard, then change divider
    Note over P: Wait 200 ms after ACK, change port baud
    P->>F: RATE_CONFIRM at new baud
    F-->>P: ACK at new baud
    P->>F: START next batch
```

A request is accepted only when the producer batch has drained and the packet engine has no pending outbound transaction. The top-level controller switches the active bit divider after the guard interval and waits for confirmation. Its default confirmation timeout is two seconds; on expiry, it restores the previous timing. Recovery from every possible lost rate-control packet has not been verified.

Only startup requires BREAK and `0x55`. The Pi transaction sequence continues across rate changes. The FPGA producer sequence restarts with each START command. The design does not attempt to decode an unannounced change in the middle of a UART frame.

## Vivado setup

The tested environment was Vivado 2025.2, with device `xc7a35tcpg236-1`. The design top is `basys3_uart_v2_top`.

To create a local project, run the following in the Vivado Tcl console:

```tcl
source /absolute/path/to/repo/scripts/create_project.tcl
```

The [Tcl helper](../scripts/create_project.tcl) is provided for convenience; it has not been run in Vivado as part of the repository packaging. Alternatively, create a VHDL project manually, add the four files in `rtl/`, the original [XDC](../constraints/basys3_uart.xdc) and both files in `simulation/`. Set the simulation files to VHDL 2008.

Run behavioral simulation before synthesis and implementation. Program the board with the generated bitstream and matching debug-probes file. If an ILA net cannot be resolved during implementation, review the debug-net connections in the XDC without changing the physical pin assignments.

| Testbench | Coverage |
| --- | --- |
| [tb_uart_v2_smoke](../simulation/tb_uart_v2_smoke.vhd) | Initial training, independent data transfers and CRC/ACK |
| [tb_uart_rate_switch](../simulation/tb_uart_rate_switch.vhd) | 115200 to 230400 baud transition, followed by another batch |

The rate-switch testbench uses a shortened 20 ms guard. The trace shows the bit time changing from 8681 ns to 4340 ns, six expected ACK flags asserted, two FPGA batches and no error LED assertion.

## Host verification

Enable the Pi hardware UART, disable its serial console and install PySerial. Keep the four host scripts together in `python/`. Press BTNC on the FPGA before starting each independent hardware test.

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

The randomized test defaults to seed `20261129`. Use `--plan` to print its deterministic schedule without opening a serial port. The long tests keep the Pi transaction count below 16-bit sequence wrap.

### Fault injection

Reset the board before each of these tests:

```bash
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault pi-crc
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault lost-pi-ack
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault lost-fpga-ack
python3 uart_v2_test.py --baud 115200 --blocks 12 --fault fpga-nack
```

The earlier experiments exercised corrupted CRCs, discarded FPGA ACKs, withheld host ACKs and NACK-triggered retransmission. All four scenarios completed successfully. These experiments tested the reliable packet protocol, not arbitrary faults during baud negotiation.

## Interpretation of the results

The final randomized run completed 46 batches with 45 coordinated changes and 40,000 application blocks in each direction. The final Pi sequence of 40,136 accounts for 40,000 DATA transactions, 46 START commands and 90 rate-control commands. The host checks FPGA-generated payloads; Pi-to-FPGA completion is established through valid acknowledgements. The reported retry and duplicate counters describe the application batches and should not be read as a comprehensive count of every switch-control retry.

The original ILA configuration captures the initial auto-baud output, counters, RX/TX activity and packet events. It does not expose the active baud-divider override. To capture this directly, add `active_baud_code` and `active_bit_clocks` as probes and rebuild. The verified rate changes are supported by the simulation and host transcripts.

The measured application goodput is lower than the raw line rate because of packet overhead, stop-and-wait acknowledgements and host pacing. This is a bounded, batch-based implementation, not a general-purpose continuous streaming transport.

See the [experimental evidence](../results/README.md) and [full research paper](../Adaptive_Multi_Baud_UART_Research_Report_Conclusion_References.pdf) for measurements and fault-tree analysis.
