# Launch from Vivado Tcl Console: source /path/to/repo/scripts/create_project.tcl
# Recreates the active design; the archived pin/debug constraints are unchanged.
set root [file normalize [file join [file dirname [info script]] ..]]
create_project adaptive_uart [file join $root build adaptive_uart] -part xc7a35tcpg236-1
set_property target_language VHDL [current_project]
foreach name {uart_autobaud uart_runtime_8o1 uart_bidir_engine basys3_uart_v2_top} {
    add_files -fileset sources_1 [file join $root rtl $name.vhd]
}
add_files -fileset constrs_1 [file join $root constraints basys3_uart.xdc]
foreach name {tb_uart_rate_switch tb_uart_v2_smoke} {
    set tb [file join $root simulation $name.vhd]
    add_files -fileset sim_1 $tb
    set_property file_type {VHDL 2008} [get_files $tb]
}
set_property top basys3_uart_v2_top [get_filesets sources_1]
set_property top tb_uart_rate_switch [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
