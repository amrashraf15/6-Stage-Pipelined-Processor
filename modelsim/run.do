# Run from the project root. Optional parameters are Tcl variables.
if {![info exists processor_testbench]} {set processor_testbench processor_tb}
if {![info exists processor_dynamic]} {set processor_dynamic false}
if {![info exists processor_memory]} {set processor_memory testbench/programs/demo.mem}
if {![info exists processor_expected]} {set processor_expected 00000005}
if {![info exists processor_wave]} {set processor_wave true}

do modelsim/compile.do
set options [list]
if {$processor_testbench ne "memory_tb"} {
    lappend options "-gDYNAMIC_PREDICTION=$processor_dynamic"
}
if {$processor_testbench eq "processor_tb"} {
    lappend options "-gMEMORY_FILE=$processor_memory" "-gEXPECTED_OUTPUT=$processor_expected"
}
vsim -onfinish stop -voptargs=+acc {*}$options work.$processor_testbench
if {$processor_wave && $processor_testbench ne "memory_tb"} {
    view wave
    do testbench/waveforms/wave.do
}
run -all
if {$processor_wave && $processor_testbench ne "memory_tb"} {wave zoom full}
