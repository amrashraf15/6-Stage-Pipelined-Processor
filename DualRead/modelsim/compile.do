# Source paths are relative to the project root.
if {![file isdirectory work]} {vlib work}
set source_list [open src/sources.txt r]
set rtl_files [split [string trim [read $source_list]] "\n"]
close $source_list
vcom -93 {*}$rtl_files
vcom -2008 {*}[glob testbench/*_tb.vhd]
