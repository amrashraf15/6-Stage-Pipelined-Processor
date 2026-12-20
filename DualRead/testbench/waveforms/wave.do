# The driver sets processor_testbench before loading this file; default to processor_tb if loaded standalone.
if {![info exists processor_testbench]} {
    set processor_testbench processor_tb
}
set tb sim:/$processor_testbench
set cpu $tb/dut
add wave -label CLK $cpu/clk_input
add wave -label RESET $tb/reset
add wave -label INTERRUPT $tb/interrupt
add wave -hex -label IN.PORT $tb/input_port
add wave -hex -label OUT.PORT $tb/output_port
add wave -hex -label PC $cpu/fetch_pc
add wave -hex -label SP $cpu/stack_pointer
add wave -binary -label CCR $cpu/flags
for {set i 0} {$i < 8} {incr i} {
    add wave -hex -label R$i $cpu/regfile/q_regs($i)
}
