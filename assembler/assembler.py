"""Assemble a CMPS 301 program into a binary .mem image and optionally a Quartus .mif."""

import argparse
from pathlib import Path
import re


MEMORY_SIZE = 4096
OPCODES = {
    "NOP": 0x00, "HLT": 0x01, "SETC": 0x02, "CMP": 0x03,
    "INC": 0x04, "OUT": 0x05, "IN": 0x06, "NOT": 0x07,
    "SWAP": 0x08, "ADD": 0x09, "SHR": 0x0A, "MOV": 0x0B,
    "IADD": 0x0C, "SHL": 0x0D, "SUB": 0x0E, "AND": 0x0F,
    "PUSH": 0x11, "POP": 0x12,
    "LDD": 0x14, "STD": 0x15, "LDM": 0x17,
    "JC": 0x18, "JMP": 0x19, "JZ": 0x1A, "JN": 0x1B,
    "INT": 0x1C, "RTI": 0x1D, "CALL": 0x1E, "RET": 0x1F,
}
REG = {f"R{index}": index for index in range(8)}

NO_OPERANDS = {"NOP", "HLT", "SETC", "RET", "RTI"}
ONE_REGISTER = {"INC", "NOT", "IN", "OUT", "PUSH", "POP"}
TWO_OPERANDS = {"MOV", "SWAP", "CMP", "SHR", "SHL", "LDM"}
THREE_OPERANDS = {"ADD", "SUB", "AND", "IADD", "LDD", "STD"}
TARGET_OPERAND = {"JZ", "JN", "JC", "JMP", "CALL", "INT"}
EXTENDED_INSTRUCTIONS = {"SHL", "SHR"}


def immediate16(operand, *, unsigned=False):
    value = int(operand, 16)
    minimum = 0 if unsigned else -0x8000
    if not minimum <= value <= 0xFFFF:
        kind = "unsigned 16-bit value" if unsigned else "16-bit value"
        raise ValueError(f"{operand} is outside the range for a {kind}")
    return value & 0xFFFF


def assemble_instruction(line, data_base=0):
    opcode, *operands = re.split(r"[,\s()]+", line.strip().upper().rstrip(")"))
    if opcode not in OPCODES:
        raise ValueError(f"unknown instruction {opcode}")
    for names, count in (
        (NO_OPERANDS, 0), (ONE_REGISTER, 1), (TWO_OPERANDS, 2),
        (THREE_OPERANDS, 3), (TARGET_OPERAND, 1),
    ):
        if opcode in names and len(operands) != count:
            raise ValueError(f"{opcode} requires {count} operand(s)")

    rd = rs = rt = immediate = 0
    if opcode in {"INC", "NOT"}:
        rd = rs = REG[operands[0]]
        if opcode == "INC":
            immediate = 1
    elif opcode in {"IN", "POP"}:
        rd = REG[operands[0]]
    elif opcode in {"OUT", "PUSH"}:
        rt = REG[operands[0]]
    elif opcode == "MOV":
        rd, rt = (REG[register] for register in operands)
    elif opcode == "SWAP":
        rd, rs = (REG[register] for register in operands)
        rt = rd
    elif opcode == "CMP":
        rs, rt = (REG[register] for register in operands)
    elif opcode in {"ADD", "SUB", "AND"}:
        rd, rs, rt = (REG[register] for register in operands)
    elif opcode in {"IADD", "SHR", "SHL", "LDM"}:
        rd = REG[operands[0]]
        immediate = immediate16(operands[-1], unsigned=opcode in EXTENDED_INSTRUCTIONS)
        if opcode == "IADD":
            rs = REG[operands[1]]
        elif opcode in {"SHR", "SHL"}:
            rs = rd
    elif opcode in {"LDD", "STD"}:
        register, offset, base = operands
        rs = REG[base]
        immediate = (immediate16(offset) + data_base) & 0xFFFF
        if opcode == "LDD":
            rd = REG[register]
        else:
            rt = REG[register]
    elif opcode in TARGET_OPERAND:
        immediate = immediate16(operands[0], unsigned=True)
        if opcode == "INT" and immediate not in (0, 1):
            raise ValueError("INT index must be 0 or 1")

    return f"{OPCODES[opcode]:05b}{rd:03b}{rs:03b}{rt:03b}{immediate:016b}00"


def assemble_program(lines, legacy_data_base=False):
    words = {}
    address = 0
    for line_number, source in enumerate(lines, 1):
        line = re.split(r"[#;]", source, maxsplit=1)[0].strip()
        if not line:
            continue
        try:
            if line.split()[0].upper() == ".ORG":
                directive, value = line.split()
                address = int(value, 16)
                if not 0 <= address < MEMORY_SIZE:
                    raise ValueError(".ORG address outside 000–FFF")
                continue
            opcode = re.split(r"[,\s()]+", line, maxsplit=1)[0].upper()
            span = 2 if opcode in EXTENDED_INSTRUCTIONS else 1
            for word_index in range(span):
                if not 0 <= address < MEMORY_SIZE:
                    raise ValueError("program exceeds 4096 words")
                if address in words:
                    raise ValueError(f"address {address:03X} is already populated")
                words[address] = (line_number, line if word_index == 0 else None, span)
                address += 1
        except ValueError as error:
            raise ValueError(f"line {line_number}: {error}") from error

    base = max(words, default=-1) + 1 if legacy_data_base else 0
    image = ["0" * 32] * MEMORY_SIZE
    for address, (line_number, line, span) in words.items():
        if line is None:
            continue
        try:
            if line.upper() not in OPCODES and re.fullmatch(r"(?:0x)?[0-9a-f]+", line, re.IGNORECASE):
                raw = int(line, 16)
                if raw > 0xFFFFFFFF:
                    raise ValueError("raw word exceeds 32 bits")
                image[address] = f"{raw:032b}"
            else:
                encoded = assemble_instruction(line, base)
                if span == 2:
                    image[address] = encoded[:14] + "0" * 17 + "1"
                    image[address + 1] = "0" * 16 + encoded[14:30]
                else:
                    image[address] = encoded
        except KeyError as error:
            raise ValueError(f"line {line_number}: invalid register {error.args[0]}") from error
        except ValueError as error:
            raise ValueError(f"line {line_number}: {error}") from error
    return image


def write_mif(path, image):
    with path.open("w", encoding="ascii") as stream:
        stream.write(
            "WIDTH = 32;\nDEPTH = 4096;\nADDRESS_RADIX = HEX;\n"
            "DATA_RADIX = HEX;\nCONTENT BEGIN\n"
        )
        for address, word in enumerate(image):
            stream.write(f"    {address:03X} : {int(word, 2):08X};\n")
        stream.write("END;\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("-o", "--output", type=Path, help="binary .mem output")
    parser.add_argument("--mif", type=Path, help="also write a Quartus .mif image")
    parser.add_argument(
        "--legacy-data-base", action="store_true",
        help="reproduce the Spring assembler's automatic LDD/STD offset rebasing",
    )
    args = parser.parse_args()
    output = args.output or args.source.with_suffix(".mem")
    paths = [args.source, output]
    if args.mif:
        paths.append(args.mif)
    if len({path.resolve() for path in paths}) != len(paths):
        parser.error("source, .mem output and .mif output must use distinct files")
    try:
        image = assemble_program(
            args.source.read_text(encoding="utf-8-sig").splitlines(),
            legacy_data_base=args.legacy_data_base,
        )
        output.write_text("\n".join(image) + "\n", encoding="ascii")
        if args.mif:
            write_mif(args.mif, image)
    except (ValueError, OSError) as error:
        parser.exit(1, f"{args.source}: {error}\n")
    print(f"Assembled {len(image)} words to {output}")


if __name__ == "__main__":
    main()
