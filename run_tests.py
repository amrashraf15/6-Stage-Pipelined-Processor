"""Verify assembly images and run the processor regressions."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory

from assembler.assembler import assemble_program, write_mif


ROOT = Path(__file__).resolve().parent
PROGRAMS = Path("testbench/programs")
MODES = ("false", "true")
BENCHES = {"core": "core_tb", "interrupt": "interrupt_tb", "irq_shift": "irq_shift_tb"}
PROGRAM_CASES = {
    "demo": ("00000005", ["00000000", "00000005", "0000000A", "00000005"],
             "00000026", "4", {0x100: "00000005"}),
    "hazards": ("000000E8", ["00000000", "000000E8", "00000033", "00000073",
                            "00000074", "00000040", "00000044", "00000055"],
                "00000174", "0", {0x602: "00000073", 0x603: "00000073", 0xFFF: "00000074"}),
    "throughput": ("00000008", ["00000000", "00000005", "0000000A", "0000000F",
                               "FFFFFFEF", "0000000A", "00000008", "00000001"],
                   "0000010E", "4", {}),
}
PERFORMANCE = re.compile(
    r"PERF cycles=(\d+) retired=(\d+) cpi=\S+ "
    r"load_stalls=(\d+) data_port_cycles=(\d+) redirects=(\d+)"
)


def verify_assembler(scratch):
    # Golden machine words from the encoding table, including register and immediate fields.
    encodings = {
        "NOP": "00000000", "HLT": "08000000", "SETC": "10000000",
        "CMP R1, R2": "18280000", "INC R3": "23600004", "OUT R3": "280C0000",
        "IN R3": "33000000", "NOT R3": "3B600000", "SWAP R3, R5": "43AC0000",
        "ADD R3, R1, R2": "4B280000", "SHR R3, 10": "53600001 00000010",
        "MOV R3, R5": "5B140000", "IADD R3, R1, -1": "6323FFFC",
        "SHL R3, 20": "6B600001 00000020", "SUB R3, R1, R2": "73280000",
        "AND R3, R1, R2": "7B280000", "PUSH R3": "880C0000", "POP R3": "93000000",
        "LDD R3, -1(R1)": "A323FFFC", "STD R3, -1(R1)": "A82FFFFC",
        "LDM R3, FFFF": "BB03FFFC", "JC 10": "C0000040", "JMP 10": "C8000040",
        "JZ 10": "D0000040", "JN 10": "D8000040", "INT 1": "E0000004",
        "RTI": "E8000000", "CALL 10": "F0000040", "RET": "F8000000",
    }
    for instruction, expected in encodings.items():
        words = expected.split()
        code = assemble_program([instruction])[:len(words)]
        actual = [f"{int(word, 2):08X}" for word in code]
        if actual != words:
            raise ValueError(f"{instruction}: encoded {actual}, expected {words}")

    rejected = [
        ["RESET"], ["ADD"], ["INT 2"], ["JMP -1"], ["SHL R1, -1"], ["POP R8"],
        [".ORG FFF", "SHL R1, 1"], ["NOP", ".ORG 0", "HLT"],
    ]
    for source in rejected:
        try:
            assemble_program(source)
        except ValueError:
            continue
        raise ValueError(f"Assembler accepted invalid source {source}")
    if int(assemble_program(["0xADD"])[0], 2) != 0xADD:
        raise ValueError("Explicit raw ADD word was not encoded")

    for source in sorted((ROOT / PROGRAMS).glob("*.asm")):
        image = assemble_program(source.read_text(encoding="utf-8-sig").splitlines())
        if image != source.with_suffix(".mem").read_text(encoding="ascii").splitlines():
            raise ValueError(f"Stale image for {source.name}")
        if source.stem == "demo":
            generated = scratch / "program.mif"
            write_mif(generated, image)
            if generated.read_text() != (ROOT / "quartus/program.mif").read_text():
                raise ValueError("Quartus demo MIF does not match the assembled demo")
    print("Assembler PASS (29 encodings, invalid input, all .mem files and the Quartus .mif)")


def tcl_check(base, signal, expected):
    return (
        f"set actual [examine -radix hex {base}/{signal}]\n"
        f'if {{![string equal -nocase $actual "{expected}"]}} '
        f'{{error "Expected {signal}={expected}, got $actual"}}'
    )


def test_cases():
    yield "ram", "-", "memory_tb", []
    for mode in MODES:
        prediction = [f"-gDYNAMIC_PREDICTION={mode}"]
        for name, bench in BENCHES.items():
            yield name, mode, bench, prediction
        for name, (output, *_) in PROGRAM_CASES.items():
            yield name, mode, "processor_tb", [
                *prediction, f"-gMEMORY_FILE={PROGRAMS.as_posix()}/{name}.mem",
                f"-gEXPECTED_OUTPUT={output}",
            ]


def regression_script():
    lines = ["onerror {quit -code 1 -f}", "onbreak {resume}", "do modelsim/compile.do"]
    for name, mode, bench, options in test_cases():
        base = f"sim:/{bench}/dut"
        lines.extend([
            f'puts "CASE {name} {mode}"',
            f"vsim -onfinish stop -voptargs=+acc {' '.join(options)} work.{bench}",
            "run -all",
        ])
        if name in PROGRAM_CASES:
            _, registers, pc, ccr, memory = PROGRAM_CASES[name]
            lines.extend([
                tcl_check(base, "fetch_pc", pc),
                tcl_check(base, "flags", ccr),
                tcl_check(base, "stack_pointer", "00000FFF"),
            ])
            lines.extend(tcl_check(base, f"regfile/q_regs({i})", value)
                         for i, value in enumerate(registers))
            lines.extend(tcl_check(base, f"memory/memory({address})", value)
                         for address, value in memory.items())
        elif name in ("interrupt", "irq_shift"):
            pc, ccr, resume = (("00000133", "4", "00000120") if name == "interrupt"
                               else ("00000113", "0", "00000104"))
            lines.extend([
                tcl_check(base, "stack_pointer", "00000FFF"),
                tcl_check(base, "fetch_pc", pc),
                tcl_check(base, "flags", ccr),
                tcl_check(base, "memory/memory(4095)", resume),
            ])
        lines.append("quit -sim")
    lines.append("quit -code 0 -f")
    return "\n".join(lines) + "\n"


def verify_simulation(transcript):
    sections = re.split(r"(?m)^CASE (\S+) (\S+)\s*$", transcript)
    expected = {(name, mode): bench for name, mode, bench, _ in test_cases()}
    seen = set()
    print(f"{'Program':<12} {'Dynamic':<7} {'Cycles':>7} {'Retired':>8} {'CPI':>8}")
    for name, mode, body in zip(sections[1::3], sections[2::3], sections[3::3]):
        if f"PASS {expected[name, mode]}" not in body:
            raise ValueError(f"{name} ({mode}) did not pass")
        seen.add((name, mode))
        if name == "ram":
            continue
        matches = PERFORMANCE.findall(body)
        if len(matches) != 1:
            raise ValueError(f"{name} ({mode}) did not report one HLT retirement")
        cycles, retired, stalls, data_cycles, redirects = map(int, matches[0])
        if name == "throughput" and (cycles, retired, stalls, data_cycles, redirects) != (20, 14, 0, 0, 0):
            raise ValueError("Straight-line program lost one-instruction-per-cycle throughput")
        if name == "hazards":
            expected_redirects = 5 if mode == "true" else 3
            expected_cycles = 60 if mode == "true" else 56
            if (cycles, retired, stalls, data_cycles, redirects) != (expected_cycles, 35, 6, 6, expected_redirects):
                raise ValueError(f"Hazard counters differ from expected in {mode} mode: "
                                 f"{cycles} cycles, {retired} retired, {stalls} load stalls, "
                                 f"{data_cycles} data-port cycles, {redirects} redirects")
        print(f"{name:<12} {mode:<7} {cycles:>7} {retired:>8} {cycles / retired:>8.4f}")
    if seen != expected.keys():
        raise ValueError(f"Missing simulations: {expected.keys() - seen}")


def run_simulator(command, scratch, timeout):
    result = subprocess.run(command, cwd=scratch, capture_output=True, text=True,
                            errors="replace", timeout=timeout)
    return result.returncode, result.stdout + result.stderr


def run_ghdl(simulator, scratch):
    sources = (scratch / "src/sources.txt").read_text().split()
    benches = sorted(p.relative_to(scratch) for p in (scratch / "testbench").glob("*_tb.vhd"))
    status, transcript = run_simulator([simulator, "-a", "--std=08", *sources, *benches], scratch, 60)
    if status:
        return status, transcript
    sections = [transcript]
    for name, mode, bench, options in test_cases():
        status, output = run_simulator(
            [simulator, "-r", "--std=08", bench, *options, "--assert-level=error"], scratch, 30)
        sections.append(f"CASE {name} {mode}\n{output}")
        if status:
            break
    return status, "\n".join(sections)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    backend = parser.add_mutually_exclusive_group()
    backend.add_argument("--vsim", default="vsim", help="ModelSim command or absolute executable")
    backend.add_argument("--ghdl", nargs="?", const="ghdl", help="use GHDL and the VHDL assertions")
    parser.add_argument("--log", type=Path, help="optional simulator transcript")
    args = parser.parse_args()
    simulator = shutil.which(args.ghdl or args.vsim)
    if simulator is None:
        parser.error(f"Simulator executable not found: {args.ghdl or args.vsim}")
    simulator = str(Path(simulator).resolve())
    try:
        with TemporaryDirectory(prefix="six-stage-processor-") as temporary:
            scratch = Path(temporary)
            verify_assembler(scratch)
            for part in ("src", "modelsim", "testbench"):
                shutil.copytree(ROOT / part, scratch / part)
            if args.ghdl:
                status, transcript = run_ghdl(simulator, scratch)
            else:
                (scratch / "verify.do").write_text(regression_script(), encoding="ascii")
                status, transcript = run_simulator([simulator, "-c", "-do", "verify.do"], scratch, 180)
        if args.log:
            args.log.write_text(transcript, encoding="utf-8")
        if status or re.search(r"\*\* (?:Error|Failure|Fatal):", transcript):
            raise ValueError(transcript)
        verify_simulation(transcript)
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
