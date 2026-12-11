# SixStagePipelinedProcessor

This project is a small CPU written in VHDL. It runs assembly programs, performs arithmetic, reads and writes memory, and sends 32-bit values to an output port. It uses six pipeline stages so that several instructions can be in progress at the same time. **Von Neumann** means there is one memory for instructions and data, including the stack and the interrupt table.

The assembler produces one memory image for simulation and another for the FPGA build.

```text
Assembly source (.asm)
    -> Python assembler
        -> .mem image -> ModelSim RAM -> testbench, waveform, and CPI
        -> .mif image -> Quartus RAM  -> Cyclone V FPGA build
```

## 1. Run it before reading the VHDL

Open **ModelSim Intel FPGA Starter Edition** and use its **Transcript** panel. In the first command, use the path to the folder that contains this README, with forward slashes and braces.

```tcl
cd {F:/CUFE/Arch/SixStagePipelinedProcessor}
set processor_testbench processor_tb
set processor_dynamic false
set processor_memory testbench/programs/demo.mem
set processor_expected 00000005
do modelsim/run.do
```

The macro compiles the RTL and testbenches, loads `work.processor_tb`, opens the Wave window, and runs the checked-in demo. The testbench asserts reset at startup and terminates when the processor halts. Look for `PASS processor_tb OUT=00000005` and `PERF cycles=24 retired=11`. You can compile separately with `do modelsim/compile.do`.

The waveform shows CLK, RESET, INTERRUPT, IN.PORT, OUT.PORT, PC, SP, CCR and R0–R7. Watch reset release, the branch redirect, R3 becoming 5, and OUT.PORT becoming 5 before the CPU clock stops. Check the register and memory values directly in the Transcript.

```tcl
examine -radix hex sim:/processor_tb/dut/regfile/q_regs(3)
examine -radix hex sim:/processor_tb/dut/memory/memory(256)
```

Both commands should return `00000005`. ModelSim takes the array index in decimal. Word address `100` in hex is index 256.

## 2. The state the processor keeps

| State | What it means |
|---|---|
| **R0–R7** | Eight writable 32-bit general-purpose registers. R0 behaves like the other seven registers. |
| **PC** | The 32-bit program counter. `fetch_pc` in the waveform is the address of the next pending fetch, so it can be ahead of instructions still passing through the pipeline. Each fetched word advances the sequential address by one. |
| **SP** | The 32-bit stack pointer. It resets to hex `FFF`. A push writes at the current SP and then decrements it. A pop increments SP and reads at the new address. |
| **CCR** | The condition code register. Bits 0, 1 and 2 are Z (zero), N (negative) and C (carry). Bit 3 is reserved. Conditional jumps test these flags. |
| **Unified RAM** | One synchronous port serves 4,096 words of 32 bits. The low 12 address bits select a word. The RAM registers the result of a read on the edge that accepts the address. |
| **IN.PORT and OUT.PORT** | Fetch samples the input port and carries that sample with the instruction. `IN` saves it to a register. `OUT` latches an operand in the output port during Write Back. |

RAM is **word-addressed**. Addresses `100` and `101` are adjacent 32-bit words. Locations 0–3 contain the entry addresses for reset, external IRQ, `INT 0` and `INT 1`, in that order. For example, a 32-bit value of `00000010` in RAM word 0 starts the program at hex address `010`.

## 3. How the components communicate

```mermaid
flowchart LR
    PC["PC and next-address selection"] --> F["Fetch"]
    F -->|"PC and input sample"| D["Decode"]
    D -->|"Operands and controls"| X1["Execute 1"]
    X1 -->|"Results and address inputs"| X2["Execute 2"]
    X2 -->|"Address and access controls"| M["Memory"]
    M -->|"Destination and control metadata"| W["Write Back"]
    F -->|"Instruction request"| A["RAM arbiter"]
    M -->|"Data request"| A
    A -->|"One selected request"| RAM[("Shared RAM")]
    RAM -->|"Instruction word"| D
    RAM -->|"Load or return value"| W
    D -->|"Register numbers"| R["Register file"]
    R -->|"Read values"| D
    W -->|"Write values"| R
    X1 -->|"Operands and operation"| ALU["ALU"]
    ALU -->|"Result and flags"| X1
    X1 -->|"Flag updates"| CCR["CCR"]
    CCR -->|"Branch flags"| X2
    X2 -->|"Branch correction"| PC
    W -->|"OUT operand"| OUT["OUT.PORT"]
```

The [full schematic](docs/architecture/Processor_Schematic_High_Resolution.png) shows signal paths and bus widths. The diagram above follows the normal instruction path. Reset, interrupt entry and returns also use the shared RAM and can supply a new PC.

| Stage | Work done during the stage | What crosses the next boundary |
|---|---|---|
| **Fetch (F)** | Selects the next word address and requests it from RAM. Saves the request's PC and sampled input. | `if_id_tag` identifies the word now on the registered RAM output. Fetch also requests a second word when required by a shift. |
| **Decode (D)** | Extracts the opcode, register fields and immediate. The control decoder decides which register inputs, writes, ALU operation and RAM operations the instruction needs. The register file returns both selected operands. | `id_ex` carries the instruction's PC, operands, register numbers, immediate, prediction and control bits into EX1. |
| **Execute 1 (EX1)** | Replaces stale register operands with forwarded values when needed. Runs the ALU, updates flags for ALU instructions, and prepares store data, stack addresses and register results. | `ex1_ex2` carries the result packets, branch information and values for an effective address or stack access. |
| **Execute 2 (EX2)** | Resolves branches and calculates the effective address for LDD/STD. Stack instructions already have an address prepared by EX1. | `ex2_mem` carries the selected address, store word, RAM enables and Write Back information. |
| **Memory (MEM)** | Performs the selected RAM read or write. ALU-only instructions pass through with their results. | `mem_wb` carries the destination and control metadata. For a load or return, the matching word is on the registered RAM output. |
| **Write Back (WB)** | Writes the result to a register, updates the output port, or completes a control operation such as RET, RTI or HLT. SWAP can write two registers. | A valid instruction reaching this stage counts as one retirement. |

Each pipeline boundary has a **valid bit**. A rising clock edge advances valid work and can insert an empty record, called a **bubble**. For example, with three ordinary ALU instructions and a ready port, their stages overlap as follows. Boot and interruptions are outside this illustration.

```text
Clock cycle       1    2    3    4    5    6    7    8
Instruction A     F    D   EX1  EX2  MEM   WB
Instruction B          F    D   EX1  EX2  MEM   WB
Instruction C               F    D   EX1  EX2  MEM   WB
```

An ALU instruction still crosses all six stages. Once the pipeline is full, independent instructions can reach WB on successive clocks. The [architecture audit](docs/architecture_audit.md) lists the fields and widths of all five boundaries.

### When instructions compete or depend on each other

- **Register dependency.** In `ADD R1, R2, R3` followed by `INC R1`, the ADD result is ready before it reaches the register file. EX1 forwards the latest matching value. Its priority is EX2, then MEM, then WB. Decode also bypasses a WB write that takes place on the edge when it latches its operands.
- **Load-use dependency.** In `LDD R1, 100(R0)` followed by `INC R1`, the new R1 comes from RAM. Decode holds INC while LDD is in EX1 or EX2. When the load reaches MEM, Decode can issue the consumer on the edge that captures the RAM result. The consumer then receives the value from the WB bypass. Unused source fields do not create dependencies.
- **Fetch versus MEM.** An instruction fetch and a data access can request RAM in the same cycle. The arbiter gives the data access priority and keeps the pending fetch address. A separate hold record keeps a stalled instruction or shift header safe if RAM's output is reused.
- **Branch recovery.** Static mode predicts that JZ, JN and JC fall through. It fetches the encoded target for JMP and CALL. EX2 checks the actual condition. On a wrong prediction it redirects Fetch and invalidates younger work before that work can update registers, flags, the stack or memory. A taken conditional jump clears the tested flag. The optional dynamic revision adds a global two-bit saturating counter for conditional predictions.

### How execution starts, returns, and stops

- **Reset.** Clears the CPU state and starts a synchronous read of RAM word 0. The returned word selects the first instruction address.
- **CALL and RET.** CALL pushes the address after the call and transfers to the target. RET reads the return address from the stack and resumes there.
- **Interrupt and RTI.** An external edge requests an interrupt. Accepted older instructions finish so any older branch can resolve. The CPU stacks the resolved continuation address, saves CCR and reads vector 1. `INT 0` and `INT 1` push the software return address and read vectors 2 and 3. RTI restores the stacked PC and saved CCR. The design has one saved CCR context. A nested interrupt can overwrite it.
- **HLT.** Younger issue stops and the accepted HLT advances to WB. The processor then deasserts `clk_enable`. In the demo bench this stops the CPU clock. Reset re-enables the clock so execution can start again.

## 4. Follow the demo from a source line to the waveform

Open [demo.asm](testbench/programs/demo.asm) next to the Wave window. All addresses and values in the table are hexadecimal.

| Word address | Instruction or data | What you can follow |
|---|---|---|
| `000` | Reset vector `010` | The first instruction comes from address `010` after reset. |
| `010–015` | LDM, SHL and CMP | R1 starts at 5. SHL makes it `A`. The comparison with R2 sets Z. The SHL header at `012` uses a second word at `013` for its count. |
| `016` | `JZ 20` | Static prediction starts down the fall-through path. EX2 sees Z set, redirects to `020`, and clears Z. The three words at `017–019` are on the failure path. |
| `020–021` | `SHR R1, 1` and its count | R1 returns to 5. |
| `022` | `STD R1, 100(R0)` | EX2 computes the address `100` because R0 is 0. MEM stores R1 there. |
| `023` | `LDD R3, 100(R0)` | MEM reads the same word and WB writes 5 to R3. |
| `024–025` | `OUT R3`, `HLT` | OUT uses the loaded result when it becomes available. WB updates OUT.PORT to 5, then HLT retires. |

One instruction word has a five-bit opcode, three three-bit register fields, a 16-bit immediate or offset, and two low bits. For example, the assembler encodes `LDM R1, 5` as `B9000014`. The processor decodes it as an LDM to R1 with immediate 5. SHR and SHL set the extension bit in their header and take the count from the low 16 bits of the next word. The official behavior and the team's bit layouts are documented separately. [Assignment specification](docs/architecture/architecture_project_specification.pdf) · [Instruction encoding](docs/architecture/02_Instruction_Set_and_Encoding.pdf) · [Control truth table](docs/architecture/03_Control_Unit_Truth_Table.pdf)

| Group | Supported instructions |
|---|---|
| Basic and I/O | NOP, HLT, SETC, NOT, INC, OUT, IN |
| Register and ALU | MOV, SWAP, ADD, SUB, AND, IADD, CMP, SHR, SHL |
| Memory and stack | LDM, LDD, STD, PUSH, POP |
| Control | JZ, JN, JC, JMP, CALL, RET, INT, RTI |

## 5. Find the implementation

Start with the top level and follow the stage records. Open a component when the top level sends signals to it.

| File | What to look for |
|---|---|
| [src/processor_top.vhd](src/processor_top.vhd) | Entity `processor` wires everything together. Start with the component instances, then follow `if_id_tag`, `id_ex`, `ex1_ex2`, `ex2_mem` and `mem_wb`. `execute_one` and `execute_two` build stage outputs. `advance_pipeline` updates the stage registers and CPU state. |
| [src/control/control_unit.vhd](src/control/control_unit.vhd) | Opcode constants and the `decode` function. The control record describes register uses and writes, memory enables, flag updates and ALU selection. |
| [src/components/register_file.vhd](src/components/register_file.vhd) | Two combinational read ports and two rising-edge write ports. The register array is `q_regs`. |
| [src/components/alu.vhd](src/components/alu.vhd) | Arithmetic, logic and shifts. EX1 sends two operands and an operation selector, and receives the result and Z/N/C. |
| [src/memory/unified_memory.vhd](src/memory/unified_memory.vhd) | Single-port RAM. The top level supplies address, read and write enables, and write data. The RAM returns registered read data. |
| [src/control/branch_predictor.vhd](src/control/branch_predictor.vhd) | Optional conditional predictor. It receives EX2 branch outcomes and supplies a direction for the next-fetch decision. |
| [assembler/assembler.py](assembler/assembler.py) | Converts mnemonics and operands into machine words, places them at word addresses, and writes the RAM images. |
| [testbench/processor_tb.vhd](testbench/processor_tb.vhd) | Generic demo and custom-program bench. It supplies clock and reset, checks for HLT, and can assert the expected output. |
| [modelsim/run.do](modelsim/run.do) | Interactive entry point. Calls the compile macro, passes bench options and sets up the Wave window. |
| [quartus/SixStagePipelinedProcessor.qpf](quartus/SixStagePipelinedProcessor.qpf) | FPGA project with static and dynamic revisions. Both target Cyclone V device `5CSEMA5F31C6`. |

To debug a wrong R3 value in the demo, trace it backward. Inspect `mem_wb` and `ram_read_data`, then `ex2_mem.address`. If the address is wrong, look at the EX2 base and offset. If the loaded value is correct but OUT is wrong, check the EX1 operand forwarding and the load-use stall.

## 6. Run your own program and the regression suite

1. Write a file such as `my_program.asm` at the project root. Use `.ORG` for a hexadecimal word address, set the reset vector at word 0, and end the executed path with HLT. See the demo for vector and data syntax. The assembler uses numeric word addresses. Write hex data that spells a mnemonic with an explicit `0x` prefix, such as `0xADD`. Allow two words for each SHR and SHL when calculating targets.
2. From the project root in PowerShell, assemble the program.

   ```powershell
   python .\assembler\assembler.py .\my_program.asm -o .\my_program.mem
   ```

3. In ModelSim, run `quit -sim` first if a simulation is already loaded. Then select the image and run the bench.

   ```tcl
   set processor_testbench processor_tb
   set processor_dynamic false
   set processor_memory my_program.mem
   set processor_expected SKIP
   do modelsim/run.do
   ```

   Replace `SKIP` with eight uppercase hex digits to check the final OUT automatically. The bench requires HLT either way. Edit and reassemble the program, then reload the simulation to initialize RAM from the updated image.

The batch suite uses Python 3 and ModelSim. It assembles golden instruction encodings, checks the committed RAM images, and exercises both predictor modes. The interactive waveform uses ModelSim. Optional GHDL runs the VHDL assertions and measures CPI.

```powershell
python .\run_tests.py --log modelsim_results.log
python .\run_tests.py --ghdl
```

| Bench or program | What it checks |
|---|---|
| `processor_tb` with `demo.mem` | First-run program, branch redirect, store and load, and HLT output. |
| `core_tb` | Broad ISA coverage, stack and software interrupts, and restart after HLT. |
| `interrupt_tb`, `irq_shift_tb` | Precise resume addresses and CCR restoration after an IRQ during a branch or a two-word shift. |
| `processor_tb` with `hazards.mem` or `throughput.mem` | Operand forwarding, wrong-path suppression, memory contention and straight-line throughput. |
| `memory_tb` | Synchronous RAM read timing, initialization and write/read behavior. |

**CPI** is clock cycles divided by retired instructions. The monitor starts on the first rising clock edge after reset release and stops when HLT retires. It includes boot, pipeline fill, stalls, flushes and the cycles through HLT. Every valid instruction reaching WB counts once. A shift extension belongs to its instruction, and bubbles add no retirements. Demo CPI is `24 / 11 = 2.1818`. [Full coverage and measurements](docs/verification.md)

## 7. Build the FPGA version

The demo MIF is already in `quartus/program.mif`. To synthesize another program, generate its binary image for ModelSim and its MIF for Quartus from the same assembly source:

```powershell
python .\assembler\assembler.py .\my_program.asm -o .\my_program.mem --mif .\quartus\program.mif
```

Open `quartus/SixStagePipelinedProcessor.qpf` in **Quartus Prime Lite 16.1.0.196** with Cyclone V support. Select revision `processor_static`, top-level entity `processor`, and device `5CSEMA5F31C6`. Start full compilation. You can also run the static build from the project root if Quartus is on PATH.

```powershell
Set-Location .\quartus
quartus_sh --flow compile SixStagePipelinedProcessor -c processor_static
```

After a successful build, check **Compilation Report → Flow Summary** for ALMs, total registers and nonzero total block memory bits. Confirm M10K allocation in the Fitter RAM report and find the programming file in `quartus/output_files`. Use the `processor_dynamic` revision for the optional dynamic predictor. Generic synthesis inferred a 4,096 × 32 RAM. Physical M10K mapping, resource counts and the programming file await a Quartus build.

## 8. Troubleshooting

| What you see | Where to look |
|---|---|
| ModelSim cannot open the image | Run `pwd` in the Transcript. The macros and program paths assume the project root. Check `processor_memory` and confirm the assembler produced the file. |
| The bench reaches its HLT timeout | Inspect RAM word 0 and the PC. Check branch targets and whether the program reaches HLT. Recount all multiword shifts. |
| A dependent instruction sees an old value | Compare its EX1 operands with the producer in EX2, MEM or WB. For a load, check `load_stall` and the pair `mem_wb` and `ram_read_data`. |
| Fetch pauses or jumps unexpectedly | Check `data_access` for RAM arbitration. For branches, compare `branch_taken`, `redirect`, the CCR, and the EX2 prediction. |
| A return reaches the wrong address | Inspect the SP and the stack word. Check that CALL or interrupt entry pushed the intended continuation and that RET or RTI reads it from the incremented SP. |
| Quartus cannot find the MIF | Build from `quartus/` and confirm `program.mif` is there. The RAM initialization attribute uses that filename. |
