# Start in the project root. Example: do ta/run.do T06
if {![info exists 1]} {error "Use do ta/run.do T01"}
set testcase [string toupper $1]
if {![regexp {^(T0[1-7]|C0[1-3])$} $testcase]} {error "Choose T01-T07 or C01-C03"}
catch {quit -sim}
do modelsim/compile.do
vcom -2008 ta/ta_tb.vhd
set processor_testbench ta_tb
vsim -onfinish stop -voptargs=+acc -gDYNAMIC_PREDICTION=false -gTEST_ID=$testcase -gMEMORY_FILE=ta/images/$testcase.mem work.ta_tb
view wave
do testbench/waveforms/wave.do
run -all
wave zoom full
