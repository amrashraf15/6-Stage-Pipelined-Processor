# Architecture audit before changes

The pasted task asks for an incremental refactor of the supplied implementation. The official assignment defines the six stages, ISA behavior, RAM and FPGA requirements. The Phase 1 report, encoding table, control table and schematic define this team's instruction encoding and datapath.

## Project inventory

| File or area | Role |
|---|---|
| `processor.vhd` | Integrates Fetch, Decode, EX1, EX2, MEM and WB. Contains the stage registers, PC and stack sequencing, interrupt/vector controller, dependency checks, operand bypass, RAM arbitration and I/O. |
| `control_unit.vhd` | Five-bit opcodes and combinational decode. Enables source and destination fields, RAM operations, flag updates and the ALU input selection. |
| `ALU.vhd` | Shared add/subtract path, bitwise operations, pass B, and saturating shift counts. Subtraction carry denotes no borrow. |
| `reg_file.vhd` | Eight writable 32-bit GPRs, with two combinational read ports, two rising-edge write ports and reset. |
| `reg_file_memory.vhd` | Shared single-port 4,096 × 32 synchronous RAM with TextIO initialization in simulation, a Quartus MIF, and an M10K inference attribute. Reads update Q on the sampling edge. Writes and idle cycles retain Q. |
| `branch_predictor.vhd` | Optional global two-bit saturating counter. The static revision omits the counter. |
| `assembler.py`, `program.*`, `tests/*.asm` and images | Convert 32-bit words from hex assembly, build two-word shifts, populate reset and interrupt vectors, and supply binary and Quartus images. |
| `tests/*.vhd`, `run_tests.py`, `run.do` | Core, IRQ, RAM and demo simulation. The Tcl script builds the wave view. The Python runner targets GHDL. |
| `Fall2026.qpf`, `fall_*.qsf` | Static and dynamic Quartus revisions for 5CSEMA5F31C6. |
| `docs/` | Phase 1 report, schematic, encoding table and control truth table. |

## Stage boundaries and dataflow

| Boundary | Original logical contents |
|---|---|
| IF/ID, 65 bits | Valid bit, instruction word address and sampled input. The parallel registered RAM Q supplies the word. |
| ID/EX1, 190 bits | Valid, prediction, opcode, decode controls, PC, extended immediate, input sample, two read values and four GPR selectors. |
| EX1/EX2, 241 bits | Validity, prediction and access controls, opcode, PC, immediate, base, stack address, store data and two destination packets. |
| EX2/MEM, 145 bits | WB metadata, RAM write enable, selected address and store value. |
| MEM/WB, 80 bits | Validity, RAM read, opcode, software vector index and two destination packets. Registered RAM Q supplies read data. |

The schematic's PC and request muxes select sequential, predicted, corrected, vector and return addresses. Fetch tags each accepted instruction read and advances the word PC. The held Decode record retains a stalled word or a shift header when Q is reused. A separate tag identifies a shift's second word. Decode expands immediates, reads GPRs, and bypasses writes from the WB edge into ID/EX1. EX1 forwards EX2 over MEM over WB, computes ALU values and prepares operands and stack accesses. EX2 resolves branches against the older CCR state and adds the LDD/STD offset. MEM arbitrates for the unified RAM ahead of ordinary Fetch. WB commits GPR and OUT results and completes returns, INT and HLT.

Dependencies are qualified by actual source use. A load consumer waits while LDD or POP occupies EX1 or EX2, then issues during the producer's MEM cycle and uses the matching MEM/WB result in its own EX1 cycle. SWAP supplies both destinations. Static conditional branches predict fall-through, and JMP/CALL predict the encoded target. EX2 compares prediction and actual outcome, then kills younger Decode/EX1 work on a mismatch. The branch clears its tested flag if taken. The interrupt sequencer drains accepted instructions, including any pending shift extension, and stacks the resolved continuation PC before reading the vector.

## Findings before edits

- The project directory has no Git metadata. A source checkpoint preserves the original implementation, docs, programs and settings. The existing simulation library and waveform database are generated files.
- The RTL matches the main schematic blocks and boundary widths. The static prediction block acts on the returned instruction while Decode is active and selects the next Fetch request. The optional dynamic implementation uses a global counter at the same point. No per-address predictor table exists in the Phase 1 design.
- The redirect path is incorrectly qualified by a load stall that can belong entirely to flushed instructions. This delays the corrected fetch even when the RAM port is idle.
- The vector response and return WB cycles already have the resolved address on RAM Q. The current scheduler leaves the port idle in those cycles and waits another edge to fetch the first instruction at the destination.
- The assembler exposes RESET as an instruction even though 0x10 is reserved in the encoding and decoder. An operandless ADD can be interpreted as raw hex data. Branch operands use the generic immediate parser even though targets are unsigned.
- The ALU evaluates shift-count comparisons outside shift operations. Startup deltas can trigger numeric_std metavalue warnings. The demo testbench times out through the same finish path as a successful HLT and has no result assertion.
- The tests cover much of the ISA through OUT results, but lack retirement/CPI measurements, direct state checks and a focused redirect-versus-load regression. The README points to a report filename absent from the repository.
- The official flag overview mentions carry for shifts, while the SHR instruction row specifies Z/N and the SHL row explicitly adds carry. Phase 1 resolves this by preserving carry on SHR. Phase 1 also defines no-borrow subtraction carry, signed IADD and offsets, and zero-extended LDM and targets. Keep these documented conventions.
- The Phase 1 schematic has one saved CCR register. The assignment requires preserving flags on interrupt and RTI and leaves nested interrupt behavior unspecified. Nested INT or IRQ can overwrite that context in the existing RTL. Supporting nesting would need a decision about the saved context and interrupt admission.
- HLT freezes architectural state with an output clock enable. The schematic supplies a separate reset input. An external gate driven by the enable needs a way to pass the reset edge.
- The shared-port RAM, MIF and Cyclone V configuration are present. Physical M10K allocation, ALMs, registers, warnings and programming-file generation require a full Quartus compile.
