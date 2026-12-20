# The driver sets processor_testbench before loading this file.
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
add wave -hex -label FetchAddress $cpu/ram_address
add wave -label FetchRead $cpu/ram_read
add wave -hex -label Instruction $cpu/instruction
add wave -label LoadStall $cpu/load_stall
add wave -label Redirect $cpu/redirect
add wave -label IRQEntry $cpu/servicing_irq
add wave -label Halted $cpu/halted
