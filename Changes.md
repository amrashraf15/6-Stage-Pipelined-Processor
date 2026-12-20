# Design changes since Phase 1

The CPU still has six stages, eight writable 32-bit flip-flop registers, 32-bit PC and SP, one word-addressed 4K × 32 memory, rising-edge synchronous reads, EX2 conditional resolution, and static or optional global two-bit prediction. Datapath.svg in each project is the revised block schematic. The Phase 1 drawing is historical.

| Hardware | Previous implementation | Revised implementation and reason |
|---|---|---|
| Instruction fetch | Shift header followed by a count word | Every instruction is one word. Shift count uses bits 17..2. Removes extension control and 100 extra reads from C01. |
| GPR file | Two writes, two reads | Two reads and one write. Each of the 256 register bits has one data input. SWAP takes one extra issue slot. |
| Decode | Captured both operands plus an additional WB bypass | Capture two 3-bit source IDs, a 3-bit destination, one shared auxiliary word and control tags. EX1 reads the GPRs after the edge. |
| Forwarding | Two destination packets at every producer | One destination per producer. Form exclusive selects in order EX1/EX2, EX2/MEM, MEM/WB, register file. |
| ALU | Separate left and right variable shifts and carry selects | One 33-bit left barrel handles both directions. Reverse the data before and after a right shift. Its high bit produces carry or passes the incoming C at shift zero. |
| Arithmetic | Separate SP up/down candidates | One 32-bit adder with a delta of +1 or -1 including hardware IRQ entry. PUSH writes old SP and POP reads incremented SP. |
| Address pipeline | Carried full base, immediate, stack and store buses | EX1 selects two 12-bit address inputs. EX2 adds modulo 4096. The low 12 bits yield the same RAM word for signed offsets, including FFFF = -1. SP and data remain 32-bit. |
| Result bus | Separate register, second result and store lanes | One 32-bit value carries the selected ALU result, store word, alternate branch PC, return address, or port data. Opcode and validity determine its use. |
| HLT and interrupts | Old Phase 1 assumptions varied | Clock runs through halt. Reset reboots via M[0]. One saved CCR context, one-cycle external IRQ captured and drained, INT index carried separately from the return PC. |

## Reading the RTL

In assembler/assembler.py the encoding from high to low is opcode[31..27], Rd[26..24], Ra[23..21], Rb[20..18], immediate[17..2], 00. Opcodes are unchanged. SHL R1,1 now encodes as 69200004. SHR R3,10 (hex) encodes as 53600040. Reassemble all programs and recalculate any hand-counted numeric targets after shifts. Fixed .ORG addresses retain their placement. The supplied binaries, demo MIF and internal expectations were rebuilt.

A SWAP Rd,Ra header reads old Ra as operand A and old Rd as B. The first beat writes B to Ra. Forwarded A is saved in id_ex.aux. The tail writes it to Rd. The fetching gap reserves this second slot. No younger instruction or interrupt handler can observe a partial exchange. In the waveform the physical writes do occur on adjacent edges. The first beat has swap_head set, so both counters count exactly one instruction. The Phase 1 write_second decode bit now requests this sequence. No extra assembly instruction is emitted.

Conditional branches still resolve in EX2. Static conditional jumps predict fall-through. JMP and CALL use the immediate target immediately. A predicted-taken conditional needs fall-through on a miss, so its auxiliary field carries the sequential PC. Otherwise the immediate is the recovery target. An EX2 redirect cancels younger work, including wrong-path HLT, CCR, SP and SWAP changes. Taken conditional jumps clear only the tested flag. SUB and CMP use unsigned borrow. Both logical shifts update carry with the last shifted-out bit.

The five boundaries are now represented by the IF valid bit with sampled IN and RAM Q, id_ex, ex1_ex2, ex2_mem and mem_wb. The decode record has 50 logical bits. The common result packet has 45 logical bits including a simulation retirement qualifier. Address operands, branch prediction and vector tags travel beside it. Synthesis prunes unused fields. RAM Q supplies load data at WB. LDD or POP consumers wait in Decode while the producer is in EX1 or EX2. A status output indicates HLT and never gates the clock.

## The two RAM implementations

Processor uses separate read and write addresses in a single array. Fetch and a store can proceed together. A same-address write delays fetch for one cycle so that the following request reads committed data. Data and vector reads own the read port ahead of Fetch. If a data read would overwrite a stalled instruction, a holding register saves it until issue. Independent writes let nested CALL sequences overlap instruction fetches.

DualRead uses a dedicated synchronous instruction read port and a second data read/write port in the same source array. Instruction Q holds on a stall. This removes the holding logic and saves 32 more cycles in C02. Use this version only if the Quartus Fitter confirms one physical memory image, 131,072 bits, no extra block storage and zero DSPs.

## Regression notes

The 29 assembler golden encodings, invalid input checks, internal programs and MIF consistency run in run_tests.py. A shift at FFF now fits, so the overflow test adds another instruction. The demo fetch PC after halt becomes 025. The shift IRQ resumes at 103. The internal hazard through-WB counter changes because of SWAP and memory scheduling. All TA answer comments, instruction counts and assembly sources remain unmodified. The static T02 takes 31 cycles on Processor versus 30 previously. Only C01 through C03 are scored for CPI.
