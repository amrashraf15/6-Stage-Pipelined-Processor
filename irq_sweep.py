"""Run after python verify_ta.py --both --ghdl. Pulse IRQ at successive edges around SWAP."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
from assembler.assembler import assemble_program

sim = sys.argv[1] if len(sys.argv)>1 else "ghdl"
program = """
.ORG 0
100
200
.ORG 100
LDM R0, A
LDM R7, B
PUSH R7
POP R4
SWAP R0, R4
ADD R1, R0, R4
SWAP R1, R0
SWAP R0, R1
SWAP R4, R4
OUT R0
OUT R1
OUT R4
""" + "NOP\n"*40 + """
OUT R6
HLT
.ORG 200
INC R6
RTI
"""
Path("ta_work/swap_irq.mem").write_text("\n".join(assemble_program(program.splitlines()))+"\n")
def check(case):
    mode, delay = case
    cmd = [sim,"-r","--std=08","ta_tb","-gMEMORY_FILE=swap_irq.mem","-gTEST_ID=T06",
           "-gDYNAMIC_PREDICTION="+mode,"-gIRQ_CYCLE="+str(delay),"--assert-level=error"]
    log = subprocess.check_output(cmd,cwd="ta_work",text=True,timeout=30)
    actual = re.findall(r"TA_OUT ([0-9A-F]+)",log)
    h = re.search("TA_HALT (.*)",log)[1].split()
    if actual != ["0000000B","00000015","0000000A","00000001"] or int(h[2])!=55 or h[4]!="00000FFF":
        raise ValueError((case,actual,h))
    return 1
with ThreadPoolExecutor(3) as pool:
    print("PASS SWAP and IRQ timing cases",sum(pool.map(check,[(mode,d) for mode in ("false","true") for d in range(1,27)])))
