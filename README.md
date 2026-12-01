# Adaptive Multi-Baud UART Architecture

A VHDL implementation of a reliable UART link between a Digilent Basys 3 FPGA and a Raspberry Pi 4B.

I started with a basic UART transmitter and receiver to understand serial communication at the bit level. The project grew into a bidirectional packet interface with error detection, retransmission and the ability to negotiate a new baud rate without restarting the link.

[Research paper (PDF, 28 pages)](Adaptive_Multi_Baud_UART_Research_Report_Conclusion_References.pdf) · [Implementation notes](docs/implementation.md) · [Experimental results](results/README.md)

## Design

```mermaid
flowchart LR
    Pi[Raspberry Pi 4B] <-->|UART RX / TX| PHY[UART RX / TX]
    subgraph FPGA[Basys 3 FPGA]
        AB[Auto-baud detector] --> Rate[Baud controller]
        Rate --> PHY
        PHY <--> Packet[Packet engine]
        Packet <--> FIFO[Producer FIFO]
        Packet -->|Rate request / confirm| Rate
        Packet --> Debug[LEDs and ILA]
    end
```

The implementation includes:

- UART reception with majority voting, odd parity and framing-error detection.
- Initial auto-baud detection from BREAK and `0x55`, supporting 9600 to 230400 baud.
- CRC-16 packet validation, sequence numbers, ACK/NACK, timeouts and retransmission.
- A four-entry FIFO for FPGA-generated data, with duplicate suppression.
- Coordinated baud changes between completed batches, without BREAK retraining.

The earlier fixed-rate UART, oversampling and buffered echo experiments are retained in [legacy/](legacy/README.md).

## Hardware verification

The link was tested on physical hardware with Python scripts running on the Raspberry Pi. Fault-injection tests covered corrupted CRCs, lost acknowledgements and NACK-triggered retransmission.

| Test | Blocks per direction | Baud changes | Time | Result |
| --- | ---: | ---: | ---: | --- |
| Fixed sequence | 400 | 3 | 8.936 s | Pass |
| Fixed sequence | 4,000 | 3 | 80.992 s | Pass |
| Fixed endurance | 40,000 | 3 | 801.128 s | Pass |
| Randomized switching | 120 | 7 | 4.492 s | Pass |
| Randomized endurance | 40,000 | 45 | 740.968 s | Pass |

The final endurance test used all six supported rates across 46 batches. It completed with zero reported application-batch retries or duplicate FPGA blocks. FPGA payloads were checked by the host; Pi data transfers were confirmed by acknowledgements.

![Final randomized endurance test](results/randomized-long-summary.png)

Post-route timing at 100 MHz: **WNS +1.098 ns, WHS +0.043 ns**, with no failing timing endpoints. See the [timing report](results/implementation-timing.png), [rate-switch simulation](results/rate-switch-simulation.png) and [fault-recovery captures](results/README.md).

## Hardware setup

| Basys 3 | Raspberry Pi 4B |
| --- | --- |
| JA1 / J1 (RX) | GPIO14, pin 8 (TX) |
| JA2 / L2 (TX) | GPIO15, pin 10 (RX) |
| GND | GND, e.g. pin 6 |

Use 3.3 V logic and a common ground, with the boards powered separately. The FPGA uses the 100 MHz onboard clock and BTNC for reset. The host serial device is `/dev/serial0` with 8O1 framing.

Tested tools: Vivado 2025.2, XSim, ILA and Python with PySerial. FPGA part: `xc7a35tcpg236-1`.

## Getting started

Create a Vivado project with the files in [rtl/](rtl/), the [XDC constraints](constraints/basys3_uart.xdc) and [simulation testbenches](simulation/). Set the design top to `basys3_uart_v2_top` and the simulation top to `tb_uart_rate_switch` or `tb_uart_v2_smoke`.

A [Tcl project helper](scripts/create_project.tcl) is also provided; it has not been tested separately in Vivado. See the [implementation notes](docs/implementation.md#vivado-setup) for build details.

On the Raspberry Pi, enable the hardware UART, disable the serial console and install PySerial. Keep the host scripts in the same directory. Reset the FPGA before each independent test.

```bash
cd python
python3 uart_v2_test.py --self-test
python3 uart_v2_test.py --baud 115200 --blocks 12
```

To run the final randomized workload after a fresh reset:

```bash
python3 uart_random_baud_stress.py --total-blocks 40000 --min-batch 400 --max-batch 1500 --progress-every 500
```

Additional test commands, rate codes and the packet format are documented in [Implementation notes](docs/implementation.md).

## Repository layout

| Directory | Contents |
| --- | --- |
| [rtl/](rtl/) | Final synthesizable VHDL |
| [constraints/](constraints/) | Basys 3 pin, clock and debug constraints |
| [simulation/](simulation/) | Smoke and negotiated-rate testbenches |
| [python/](python/) | Host protocol and hardware test scripts |
| [scripts/](scripts/) | Vivado project helper |
| [legacy/](legacy/) | Earlier RTL and testbenches |
| [results/](results/) | Simulation and hardware captures |
| [docs/](docs/) | Implementation notes |

## Scope

Rate changes are negotiated at batch boundaries, not in the middle of a UART frame. The Pi transaction sequence continues across changes; the FPGA producer starts its sequence again for each batch. The fault tests do not establish recovery from every possible lost rate-control message. These are limitations of the tested implementation.

---

Rajdeep Shaw · Fachhochschule Dortmund · November 2026
