# Design changes and verification

The six stages, five pipeline boundaries, instruction encodings, register file, shared RAM, stack layout and two predictor configurations follow the Phase 1 design. The architecture audit describes the incoming RTL and its relation to the schematic. [Architecture audit](architecture_audit.md)

## Changes from Phase 1

| Finding and cause | Change | Verification |
|---|---|---|
| A wrong-path load interlock could stop an EX2 redirect. The fetch enable treated a younger Decode stall as valid even when EX2 flushed it. | Redirect takes priority over the younger load interlock. A busy data port still defers the instruction fetch. The corrected address stays pending while the port is busy or IRQ drains the pipeline. | `hazards.asm` puts a load and its consumer on the wrong path. It checks recovery from predicted fall-through and predicted-taken paths, along with SP and CCR effects of younger instructions. |
| A vector read or a stack return put the new PC on registered RAM Q, then left an unused port cycle before the first fetch. | Vector response and RET/RTI WB can issue the new target read on the PC-update edge. That request is still a single synchronous RAM access. IRQs already pending at resume retain priority. | Boot, CALL/RET, INT 0/1, external IRQ and RTI pass. `irq_shift_tb` checks the first resumed instruction and reads the stacked PC. |
| A clock gate controlled by `clk_enable` could stop the synchronous reset from reaching a halted CPU. | Reset asserts the enable so the next rising edge can clear halt. The synthesis top keeps its original clock and enable ports. | `core_tb` gates the testbench clock, verifies HLT holds OUT, resets the halted CPU and verifies execution restarts. |
| EX1 result construction, EX2 address calculation and architectural commits shared one clocked process. This obscured which values crossed each stage. | Named EX1 and EX2 combinational processes build the same pipeline records. The clocked logic retains enable, flush and commit priority. MOV uses the ALU's existing pass-B result. | Both predictor modes pass the instruction and hazard programs. GHDL synthesizes both RTL configurations with all five stage boundaries in the source. |
| The ALU evaluated shift-only comparisons before the input and ALU-select signals settled. | Shift count handling now runs only for a shift. The zero flag compares the result vector directly. | Core checks carry preservation, counts 0, 16, 32 and greater than 32, and dependent shifts. ModelSim compiles and runs the shipped workloads with zero warnings. |
| The assembler accepted RESET at a reserved opcode, let bare ADD fall through to raw hex parsing, and accepted negative branch targets. | Validate mnemonics and unsigned control targets. Write a raw word matching a mnemonic with a `0x` prefix. Existing programs keep their generated machine words. | Golden words for all 29 ISA mnemonics, invalid inputs, multiword overflow, overlapping addresses, all binary images and the Quartus MIF are checked on every test run. |
| The original demo ended identically on HLT or timeout. It could hide a failed load or a loop. | The program bench asserts HLT before the deadline and can assert a known OUT value. A synthesis-excluded monitor counts execution and retirement. | The demo, hazard and throughput cases assert OUT. ModelSim also inspects architectural state and RAM. |

## Instruction and hazard coverage

| Coverage | Evidence |
|---|---|
| One-operand operations | NOP, HLT, SETC, NOT, INC, OUT and IN run in `core`, `interrupt`, `irq_shift` and `throughput`. The tests check input data, arithmetic, flags, output and halt/reset. |
| Two-operand operations | MOV, SWAP, ADD, SUB, AND, IADD, CMP, SHR and SHL run in `core`, `hazards` and `throughput`. The tests check both SWAP destinations, signed IADD, zero-extended LDM, compare flags and shift boundary counts. |
| Memory and stack | PUSH, POP, LDM, LDD and STD. Tests check signed offsets, a load followed by a dependent ALU operation or store, writes and readback at data addresses, the value at the stack top and the restored SP. |
| Control | JZ, JN, JC, JMP, CALL, RET, INT and RTI. Tests cover condition consumption, both directions of misprediction, wrong-path side-effect suppression, the stacked return address, both software vectors and external IRQ. |
| Data forwarding | `hazards` tests immediate dependence, EX2/MEM/WB forwarding, Decode/WB bypass, newest-writer priority and both SWAP outputs. `throughput` contains consecutive independent and dependent instructions with zero load or RAM stalls. |
| Structural hazards | The RAM bench asserts registered reads, Q hold through a write, RAM initialization and write/read behavior. Processor regressions overlap Fetch with data accesses and verify data, stack and return results. |
| Interrupt ordering | `interrupt` raises IRQ while the older conditional branch is in flight. The ISR reads the resolved return PC from the stack. `irq_shift` raises IRQ after a shift header and checks the stacked PC follows the extension. Both exercise CCR restoration and a return to the interrupted program. |

## Measurements

Cycle counting starts on the first rising edge after reset is released. It includes the boot-vector read, pipeline fill and drain, stalls and flushes, serial vector accesses and interrupt handler execution. It ends on the edge that retires HLT. Every valid instruction reaching WB counts once, including stores, branches, NOP and HLT. A shift extension is part of one instruction. Bubbles, flushed instructions and hardware vector or stack requests have no separate retirements. CPI is measured cycles divided by retired instructions.

The baseline was the incoming RTL with a simulation-only WB counter in a separate copy. New test programs were also run on that baseline. The shift IRQ test fired one cycle later on the baseline to hit the same point between the header and extension. Final ModelSim 2020.1 and GHDL 6.1.0 runs yielded the same counts.

| Program | Retired | Static baseline cycles / CPI | Static final cycles / CPI | Dynamic baseline cycles / CPI | Dynamic final cycles / CPI |
|---|---:|---:|---:|---:|---:|
| Demo | 11 | 25 / 2.2727 | 24 / 2.1818 | 25 / 2.2727 | 24 / 2.1818 |
| Core ISA | 84 | 165 / 1.9643 | 159 / 1.8929 | 145 / 1.7262 | 139 / 1.6548 |
| IRQ during branch | 29 | 54 / 1.8621 | 51 / 1.7586 | 56 / 1.9310 | 53 / 1.8276 |
| IRQ during shift | 12 | 38 / 3.1667 | 35 / 2.9167 | 38 / 3.1667 | 35 / 2.9167 |
| Hazards | 35 | 58 / 1.6571 | 56 / 1.6000 | 63 / 1.8000 | 60 / 1.7143 |
| Straight-line ALU | 14 | 21 / 1.5000 | 20 / 1.4286 | 21 / 1.5000 | 20 / 1.4286 |

The RAM unit test has no processor CPI. The straight-line test's 20 cycles equal 14 retirements plus six startup cycles under this measurement convention. The load-use interlock still waits while LDD/POP is in EX1 or EX2. The dependent instruction enters EX1 on the edge that registers the producer's MEM read and then uses the WB bypass. The hardware's single RAM port limits concurrent Fetch and data accesses.

## FPGA evidence and boundaries

| Item | Result |
|---|---|
| Six-stage architecture and 29 ISA encodings | Preserved and exercised in simulation. |
| ModelSim 2020.1 | 13 runs passed, including the RAM unit test and six processor programs in both modes. |
| GHDL 6.1.0 | Same 13 VHDL tests passed. Generic VHDL-93 synthesis inferred a 4096 × 32 RAM in each revision and emitted no latch diagnostics. The generated static design omitted the dynamic counter. |
| Quartus project paths and MIF | Both revisions point to the compiled RTL source list and use the demo's regenerated MIF. The device is 5CSEMA5F31C6 and the RTL requests an M10K memory. |
| Quartus 16.1.0.196, Fitter M10K, total block memory bits, ALMs, registers and warnings | Quartus was unavailable on this machine. Physical allocation, utilization, timing, Flow Summary screenshots and programming files require the target build. |

Phase 1 provides one saved CCR context. An IRQ or software INT entering an active handler can overwrite that context. Nested interrupt semantics are unspecified by the brief and need a design decision before changing the existing stack or admission policy. The team convention resolves the brief's general shift flag wording by preserving carry for SHR. The optional dynamic revision retains the original implementation's global two-bit counter and its next-fetch prediction point.
