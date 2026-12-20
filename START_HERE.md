# Phase 2 | Comparing the two revised processors

Start with **Processor**. Keep the previously passing 1,149-ALM project in a separate folder. The two folders in this archive are standalone projects. Use a single folder for each simulation, synthesis and submission. Do not combine sources, .mem files or Quartus databases from different projects.

## Windows steps

1. Extract into a new folder, for example D:/Arch/Area. Open PowerShell there.
2. Run the static build comparison with the following command. It invokes both existing Quartus projects in sequence, writes processor_static_comparison.csv and leaves the separate Fitter reports intact.

        python compare_quartus.py

   If needed, specify the executable with --quartus "C:/intelFPGA_lite/16.1/quartus/bin64/quartus_sh.exe" using your installation path. For the first project alone add --project Processor. Quartus Prime Lite 20.1.1 builds for DualRead are recorded below and in `DualRead/quartus/output_files/`.

3. The same build is available through Quartus Prime Lite 16.1.0 Build 196. Open Processor/quartus/SixStagePipelinedProcessor.qpf. Select processor_static explicitly. Check top processor, device 5CSEMA5F31C6 and default compiler settings. Start Compilation. Repeat in the other folder. Confirm Flow Summary values manually, especially if the CSV has a blank field.
4. Require a successful compile, exactly 131,072 block memory bits, M10K allocation for the unified RAM alone, zero DSPs, no unexpected latches, and a new output_files/processor_static.sof. Inspect RAM Summary and the initialization file message for program.mif. If DualRead duplicates RAM, discard that build. Compare passing static results by ALMs first, CPI and registers. The TA has not specified exact weights.
5. In the selected folder run the following two commands with ModelSim tools on PATH.

        python verify_ta.py --both
        python run_tests.py

   Expect 20 course passes, the control and ALU checks, then the internal regression results. The internal CPI includes drain and HLT. Only TA_CPI is used for discussion. For new assembly use python verify_ta.py --custom program.asm. Set the testbench stimulus to the new case if needed.
6. For the live demo, change the ModelSim working directory to the selected folder. Use the adapted course driver, for example do ta/run.do T06 or do ta/run.do C01. It compiles the direct RTL and uses preassembled binary memory files. The original run_test.do template assumes hex memory loading. Here the MEMORY_FILE generic reads the binary words directly. The clock is 10 ns, reset ends at 30 ns, and cycle zero is the rising edge at 35 ns. T06 pulses IRQ at 1030 ns for 10 ns. T07 restarts after a halted interrupt. See results/test.txt for all expected values and results/waveform.txt for independent fetch timestamps.
7. Capture the selected static Flow Summary and compile its processor_dynamic revision for the bonus. Save that Flow Summary separately. The command-line equivalent for the first folder is python compare_quartus.py --project Processor --dynamic. Archive only the selected processor and its reports as the solution.

## Measured simulation results

| Static course program | Previous | Processor | DualRead | Instructions |
|---|---:|---:|---:|---:|
| C01 | 812 | 712 | 712 | 710 |
| C02 | 348 | 333 | 301 | 233 |
| C03 | 929 | 889 | 889 | 527 |
| Total cycles | 2089 | 1934 | 1902 | 1470 |
| Combined CPI | 1.4211 | 1.3156 | 1.2939 | |

These results are verified in ModelSim-Altera 20.1 (matching GHDL 5.0.1 on `C01`–`C03`). The ten TA source programs are byte-for-byte unchanged. The new assembler produces one word per instruction. The HLT address is timed at the port and reported only when that HLT retires. The denominator excludes HLT, flushed instructions and the first internal SWAP beat. All twenty runs pass in `DualRead/results/test.txt`. Direct VHDL runs of the prebuilt course images are in `DualRead/results/direct.txt`. The repository suite (`run_tests.py`) and 30-run randomized stress suite (`30 × 1,000` operations with asynchronous IRQs) also passed.

## Synthesis comparison

| Build (Cyclone V `5CSEMA5F31C6`, default QSF) | ALMs | Total registers (Mapped) | Block memory bits | M10K / MLAB | DSP / Latches |
|---|---:|---:|---:|---:|---:|
| Previously verified source (Quartus) | 1,149 | 1,070 | 131,072 | 16 / 0 | 0 / 0 |
| DualRead `processor_static` (original Phase 2 baseline) | 713 | 651 (601) | 131,072 | 16 / 0 | 0 / 0 |
| **DualRead `processor_static` (current, Quartus 20.1.1)** | **572** | **577 (556)** | **131,072** | **16 / 0** | **0 / 0** |
| **DualRead `processor_dynamic` (current, Quartus 20.1.1)** | **584** | **577 (560)** | **131,072** | **16 / 0** | **0 / 0** |

Quartus Prime Lite 20.1.1 confirmed that `DualRead` infers a single True Dual Port M10K RAM (`131,072` bits, `16` M10K blocks, `0` MLABs, initialized from `program.mif`) rather than duplicating storage as earlier Yosys estimates suggested, while keeping all eight 32-bit GPRs (`256` FFs) in flip-flops and retaining full 32-bit `PC`/`SP` in RTL/waveforms (`SP[31:12]` is naturally trimmed by synthesis as lost-fanout because RAM is 12-bit addressed), single-cycle bidirectional barrel shifts, EX2 branch/address resolution, ID→EX1 `IN.PORT` capture, and WB register-file/OUT commits with zero asynchronous-clear registers and zero latches. Both `processor_static.sof` and `processor_dynamic.sof` compile cleanly with default QSF settings (`processor_static.qsf` has zero non-default global settings). Note: recompile both revisions in **Quartus Prime Lite 16.1.0 Build 196** on the grading machine to generate the official 16.1 Flow Summary screenshots and `.sof` files.

## Timing and hardware

The original static log has a missing processor_static.sdc, unassigned pins and negative setup and pulse-width slack. The 10 ns simulation period does not establish 100 MHz operation. Neither the posted ranking nor this comparison supplies a board clock specification. Leave grading settings unchanged. For physical board use, work in a separate copy with actual board pin locations, clock and I/O constraints. Recheck setup, hold, pulse width and unconstrained paths in TimeQuest. The new EX1 includes register read, forwarding and ALU selection, a path worth inspecting. Do not program a board using automatic pin locations.
