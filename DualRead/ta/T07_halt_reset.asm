# Setup: After the processor halts, force INTR.IN high for one cycle (it must be ignored), then reset and run again.
# Expected final state:
#   R0..R7 = 00000001 00000001 00000077 000000EE 00000000 00000000 00000000 00000000
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 000000EE
.org 0
10
.org 1
180
.org 10
LDM R0, 1
LDM R1, 1
CMP R0, R1
JZ 80                # taken
HLT                  # wrong path: flushed, must NOT halt
.org 80
LDM R2, 77
ADD R3, R2, R2
OUT R3
JMP 100
.org 100
HLT                  # the real halt
LDM R6, DEAD         # must never execute
OUT R6
.org 180
LDM R7, EEEE         # must never run (interrupt while halted)
RTI