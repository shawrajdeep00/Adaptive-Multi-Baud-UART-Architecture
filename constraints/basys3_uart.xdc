
## =========================================================
## BASYS3 - ADAPTIVE UART ARCHITECTURE & RELIABLE PACKET ENGINE
## =========================================================
##
## FPGA BOARD : Digilent Basys 3
## FPGA       : XC7A35T-1CPG236C
## CLOCK      : 100 MHz
##
## FEATURES:
## - Automatic UART baud-rate detection
## - Multi-baud UART communication
## - Bidirectional packet transmission
## - CRC-16 error detection
## - ACK / NACK and retransmission
## - Duplicate packet detection
## - Sequence number management
## - Buffered data streaming
## - FPGA hardware debugging
##
## TOP MODULE: basys3_uart_v2_top
##
## =========================================================


## ---------------------------------------------------------
## 1. SYSTEM CLOCK - 100 MHz
## ---------------------------------------------------------

set_property PACKAGE_PIN W5 [get_ports clk100mhz]
set_property IOSTANDARD LVCMOS33 [get_ports clk100mhz]

create_clock -period 10.000 -name sys_clk [get_ports clk100mhz]


## ---------------------------------------------------------
## 2. FPGA RESET - CENTRE BUTTON BTNC
## ---------------------------------------------------------

set_property PACKAGE_PIN U18 [get_ports btnC]
set_property IOSTANDARD LVCMOS33 [get_ports btnC]


## ---------------------------------------------------------
## 3. UART RECEIVE - PMOD JA1
## ---------------------------------------------------------
##
## Raspberry Pi GPIO14 (TX) --> Basys3 JA1 (RX)
##

set_property PACKAGE_PIN J1 [get_ports uart_rx_pin]
set_property IOSTANDARD LVCMOS33 [get_ports uart_rx_pin]


## ---------------------------------------------------------
## 4. UART TRANSMIT - PMOD JA2
## ---------------------------------------------------------
##
## Basys3 JA2 (TX) --> Raspberry Pi GPIO15 (RX)
##

set_property PACKAGE_PIN L2 [get_ports uart_tx_pin]
set_property IOSTANDARD LVCMOS33 [get_ports uart_tx_pin]


## ---------------------------------------------------------
## 5. FPGA DATA DISPLAY - LED0 TO LED7
## ---------------------------------------------------------
##
## Displays the last accepted data byte.
##

set_property PACKAGE_PIN U16 [get_ports {leds[0]}]
set_property PACKAGE_PIN E19 [get_ports {leds[1]}]
set_property PACKAGE_PIN U19 [get_ports {leds[2]}]
set_property PACKAGE_PIN V19 [get_ports {leds[3]}]

set_property PACKAGE_PIN W18 [get_ports {leds[4]}]
set_property PACKAGE_PIN U15 [get_ports {leds[5]}]
set_property PACKAGE_PIN U14 [get_ports {leds[6]}]
set_property PACKAGE_PIN V14 [get_ports {leds[7]}]

set_property IOSTANDARD LVCMOS33 [get_ports {leds[*]}]


## ---------------------------------------------------------
## 6. ERROR INDICATOR - LED8
## ---------------------------------------------------------
##
## Indicates detected UART or packet-engine errors.
##

set_property PACKAGE_PIN V13 [get_ports error_led]
set_property IOSTANDARD LVCMOS33 [get_ports error_led]


## ---------------------------------------------------------
## 7. CONFIGURATION VOLTAGE
## ---------------------------------------------------------

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]


## ---------------------------------------------------------
## 8. INTERNAL LOGIC ANALYZER (ILA)
## ---------------------------------------------------------
##
## The previous project's fixed ILA connections have
## intentionally been removed.
##
## The new V2 top module uses MARK_DEBUG attributes
## on its important internal signals.
##
## After synthesis, use Vivado "Set Up Debug" to select
## the signals and configure a new ILA.
##
## Recommended signals:
##
## baud_locked
## baud_code
## bit_clocks
## rx_data
## rx_valid
## tx_data
## tx_start
## tx_busy
## accepted
## duplicate
## crc_error
## retry_event
## failed
## pi_count
## fpga_count
## fifo_level
##
## Do not reuse the previous fixed debug core.
##
## ---------------------------------------------------------
## END OF CONSTRAINT FILE
## ---------------------------------------------------------

create_debug_core u_ila_0 ila
set_property ALL_PROBE_SAME_MU true [get_debug_cores u_ila_0]
set_property ALL_PROBE_SAME_MU_CNT 1 [get_debug_cores u_ila_0]
set_property C_ADV_TRIGGER false [get_debug_cores u_ila_0]
set_property C_DATA_DEPTH 4096 [get_debug_cores u_ila_0]
set_property C_EN_STRG_QUAL false [get_debug_cores u_ila_0]
set_property C_INPUT_PIPE_STAGES 0 [get_debug_cores u_ila_0]
set_property C_TRIGIN_EN false [get_debug_cores u_ila_0]
set_property C_TRIGOUT_EN false [get_debug_cores u_ila_0]
set_property port_width 1 [get_debug_ports u_ila_0/clk]
connect_debug_port u_ila_0/clk [get_nets [list clk100mhz_IBUF_BUFG]]
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe0]
set_property port_width 14 [get_debug_ports u_ila_0/probe0]
connect_debug_port u_ila_0/probe0 [get_nets [list {bit_clocks[0]} {bit_clocks[1]} {bit_clocks[2]} {bit_clocks[3]} {bit_clocks[4]} {bit_clocks[5]} {bit_clocks[6]} {bit_clocks[7]} {bit_clocks[8]} {bit_clocks[9]} {bit_clocks[10]} {bit_clocks[11]} {bit_clocks[12]} {bit_clocks[13]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe1]
set_property port_width 3 [get_debug_ports u_ila_0/probe1]
connect_debug_port u_ila_0/probe1 [get_nets [list {fifo_level[0]} {fifo_level[1]} {fifo_level[2]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe2]
set_property port_width 16 [get_debug_ports u_ila_0/probe2]
connect_debug_port u_ila_0/probe2 [get_nets [list {pi_count[0]} {pi_count[1]} {pi_count[2]} {pi_count[3]} {pi_count[4]} {pi_count[5]} {pi_count[6]} {pi_count[7]} {pi_count[8]} {pi_count[9]} {pi_count[10]} {pi_count[11]} {pi_count[12]} {pi_count[13]} {pi_count[14]} {pi_count[15]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe3]
set_property port_width 8 [get_debug_ports u_ila_0/probe3]
connect_debug_port u_ila_0/probe3 [get_nets [list {rx_data[0]} {rx_data[1]} {rx_data[2]} {rx_data[3]} {rx_data[4]} {rx_data[5]} {rx_data[6]} {rx_data[7]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe4]
set_property port_width 3 [get_debug_ports u_ila_0/probe4]
connect_debug_port u_ila_0/probe4 [get_nets [list {baud_code[0]} {baud_code[1]} {baud_code[2]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe5]
set_property port_width 8 [get_debug_ports u_ila_0/probe5]
connect_debug_port u_ila_0/probe5 [get_nets [list {tx_data[0]} {tx_data[1]} {tx_data[2]} {tx_data[3]} {tx_data[4]} {tx_data[5]} {tx_data[6]} {tx_data[7]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe6]
set_property port_width 16 [get_debug_ports u_ila_0/probe6]
connect_debug_port u_ila_0/probe6 [get_nets [list {fpga_count[0]} {fpga_count[1]} {fpga_count[2]} {fpga_count[3]} {fpga_count[4]} {fpga_count[5]} {fpga_count[6]} {fpga_count[7]} {fpga_count[8]} {fpga_count[9]} {fpga_count[10]} {fpga_count[11]} {fpga_count[12]} {fpga_count[13]} {fpga_count[14]} {fpga_count[15]}]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe7]
set_property port_width 1 [get_debug_ports u_ila_0/probe7]
connect_debug_port u_ila_0/probe7 [get_nets [list accepted]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe8]
set_property port_width 1 [get_debug_ports u_ila_0/probe8]
connect_debug_port u_ila_0/probe8 [get_nets [list baud_locked]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe9]
set_property port_width 1 [get_debug_ports u_ila_0/probe9]
connect_debug_port u_ila_0/probe9 [get_nets [list crc_error]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe10]
set_property port_width 1 [get_debug_ports u_ila_0/probe10]
connect_debug_port u_ila_0/probe10 [get_nets [list duplicate]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe11]
set_property port_width 1 [get_debug_ports u_ila_0/probe11]
connect_debug_port u_ila_0/probe11 [get_nets [list failed]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe12]
set_property port_width 1 [get_debug_ports u_ila_0/probe12]
connect_debug_port u_ila_0/probe12 [get_nets [list retry_event]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe13]
set_property port_width 1 [get_debug_ports u_ila_0/probe13]
connect_debug_port u_ila_0/probe13 [get_nets [list rx_valid]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe14]
set_property port_width 1 [get_debug_ports u_ila_0/probe14]
connect_debug_port u_ila_0/probe14 [get_nets [list tx_busy]]
create_debug_port u_ila_0 probe
set_property PROBE_TYPE DATA_AND_TRIGGER [get_debug_ports u_ila_0/probe15]
set_property port_width 1 [get_debug_ports u_ila_0/probe15]
connect_debug_port u_ila_0/probe15 [get_nets [list tx_start]]
set_property C_CLK_INPUT_FREQ_HZ 300000000 [get_debug_cores dbg_hub]
set_property C_ENABLE_CLK_DIVIDER false [get_debug_cores dbg_hub]
set_property C_USER_SCAN_CHAIN 1 [get_debug_cores dbg_hub]
connect_debug_port dbg_hub/clk [get_nets clk100mhz_IBUF_BUFG]
