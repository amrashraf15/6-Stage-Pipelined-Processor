# Design changes since Phase 1

The CPU still has six stages, eight writable 32-bit flip-flop registers, 32-bit PC and SP, one word-addressed 4K × 32 memory, rising-edge synchronous reads, EX2 conditional resolution, and static or optional global two-bit prediction. Datapath.svg in each project is the revised block schematic. The Phase 1 drawing is historical.

| Hardware | Previous implementation | Revised implementation and reason |
|---|---|---|
| Instruction fetch | Shift header followed by a count word | Every instruction is one word. Shift count uses bits 17..2. Removes extension control and 100 extra reads from C01. |
| GPR file | Two writes, two reads | Two reads and one write. Each of the 256 register bits has one data input. SWAP takes one extra issue slot. |
| Decode | Captured both operands plus an additional WB bypass | Capture two 3-bit source IDs, a 3-bit destination, one shared auxiliary word and control tags. EX1 reads the GPRs after the edge. |
| Forwarding | Two destination packets at every producer | One destination per producer. Form exclusive selects in order EX1/EX2, EX2/MEM, MEM/WB, register file. |
| ALU | Separate left and right variable shifts and carry selects | Direct single-cycle 5-stage bidirectional barrel shifter (stages 1/2/4/8 plus folded stage-5/PASS-B mux) paired with a 4-input Cyclone V arithmetic core (`ADD`, `SUB`, `AND`, `NOT` absorbed into the 32-bit adder ALMs). |
| Arithmetic | Separate SP up/down candidates | 32-bit `SP` (`0x00000FFF` on reset) updated by +1/-1 including hardware IRQ entry (reusing the `OP_INT` stack-push path). PUSH writes old SP and POP reads `SP + 1` computed in EX2. |
| Address pipeline | Carried full base, immediate, stack and store buses | EX1 registers 12-bit `address_base` (`Ra` or `SP`) and `address_offset` (`imm` for `LDD`/`STD`, `1` for `POP`/`RET`/`RTI`, `0` for pushes). EX2 adds them modulo 4096 into `mem_address`. SP and data remain 32-bit. |
| Result bus | Separate register, second result and store lanes | Split control/data pipeline registers (`ex1_*`, `ex2_*`, `wb_*`) carry one 32-bit value (ALU result, store word, alternate branch PC, return address, or sampled `IN.PORT`), 3-bit `rd`, and 3-bit/4-bit action tags (`act`) without reset/enable overhead on pure datapath flip-flops. |
| HLT and interrupts | Old Phase 1 assumptions varied | Clock runs through halt. Reset reboots via `M[0]`. Synchronous reset unified across `processor_top`, `register_file`, and `branch_predictor`. One saved CCR context; one-cycle external IRQ drains the pipeline and enters via `OP_INT` with vector tag aligned in `id_ex.rd(1..0)` to `ST_EXT`/`ST_SW0`/`ST_SW1`. |

## Reading the RTL

In assembler/assembler.py the encoding from high to low is opcode[31..27], Rd[26..24], Ra[23..21], Rb[20..18], immediate[17..2], 00. Opcodes are unchanged. SHL R1,1 now encodes as 69200004. SHR R3,10 (hex) encodes as 53600040. Reassemble all programs and recalculate any hand-counted numeric targets after shifts. Fixed .ORG addresses retain their placement. The supplied binaries, demo MIF and internal expectations were rebuilt.

A `SWAP Rd, Ra` header reads old `Rd` as `operand_b` (port B) and writes it to `Ra` on beat 1 (`ex1_rd <= id_ex.a`), while copying `id_ex.b <= id_ex.a` and setting `id_ex.tail` for beat 2. On beat 2, the EX1-to-EX1 forwarding check for port B is masked (`not id_ex.tail`) so port B reads old `Ra` (from EX2/MEM/WB forwarding or the register file) and writes it to `Rd` (`ex1_rd <= id_ex.rd`). The fetch gap reserves this second issue slot so no younger instruction or interrupt handler can observe a partial exchange. In the waveform the two WB writes occur on adjacent clock edges; beat 1 marks `swap_head` so retirement counters count `SWAP` as exactly one instruction.

Conditional branches still resolve in EX2. Static conditional jumps predict fall-through. `JMP` and `CALL` use the immediate target immediately in Decode. A predicted-taken conditional (dynamic mode) needs fall-through on a miss, so `id_ex.aux` carries the sequential PC; otherwise it carries the 16-bit immediate. For `IN Rdst`, Decode captures `IN.PORT` on the ID→EX1 clock edge into `id_ex.aux` via a 2-bit `aux_sel` mux and propagates it down the result pipeline with zero load-use stalls. An EX2 redirect cancels younger work, including wrong-path `HLT`, `CCR`, `SP`, and `SWAP` updates. Taken conditional jumps clear only the tested flag. `SUB` and `CMP` use unsigned borrow. Both logical shifts update carry with the last shifted-out bit (and leave `C` unchanged when shifting by 0).

The five pipeline boundaries are `if_valid` + RAM `instruction` Q (IF/ID), `id_ex` (ID/EX1), `ex1_*` + `address_base`/`address_offset` + `ex_pred` (EX1/EX2), `ex2_*` + `mem_address` (EX2/MEM), and `wb_*` + RAM `ram_read_data` Q (MEM/WB). Register file writes and `OUT.PORT` latching occur strictly in WB (stage 6), and `LDD`/`STD` effective address addition occurs strictly in EX2 (stage 4). `LDD` or `POP` consumers stall in Decode only on a true RAW dependency while the producer is in EX1 or EX2. Hardware interrupts reuse the `OP_INT` push path so `ram_write_data` needs no mux (`T06` takes 347 cycles instead of 343; `C01`–`C03` static CPI remains unchanged at 1.2939). A status output indicates `HLT` and never gates the clock.

## The two RAM implementations

Processor uses separate read and write addresses in a single array. Fetch and a store can proceed together. A same-address write delays fetch for one cycle so that the following request reads committed data. Data and vector reads own the read port ahead of Fetch. If a data read would overwrite a stalled instruction, a holding register saves it until issue. Independent writes let nested CALL sequences overlap instruction fetches.

DualRead uses a dedicated synchronous instruction read port and a second data read/write port in the same source array. Instruction Q holds on a stall. This removes the holding logic and saves 32 more cycles in C02. Use this version only if the Quartus Fitter confirms one physical memory image, 131,072 bits, no extra block storage and zero DSPs.

## Regression notes

The 29 assembler golden encodings, invalid input checks, internal programs and MIF consistency run in run_tests.py. A shift at FFF now fits, so the overflow test adds another instruction. The demo fetch PC after halt becomes 025. The shift IRQ resumes at 103. The internal hazard through-WB counter changes because of SWAP and memory scheduling. All TA answer comments, instruction counts and assembly sources remain unmodified. The static T02 takes 31 cycles on Processor versus 30 previously. Only C01 through C03 are scored for CPI.
