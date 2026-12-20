# Setup: Force INTR.IN high for exactly one clock cycle about 100 cycles after reset is released (inside the loop).
# Expected final state (with exactly one INTR.IN pulse):
#   R0..R7 = 00000000 00000001 00000CA8 00000000 00000000 FFFFFFFF 00000001 00000001
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 00000CA8
.org 0
10
.org 1
180
.org 10
LDM R0, 50
LDM R1, 1
LDM R2, 0
JMP 80
.org 80
ADD R2, R2, R0       # loop body, 80 iterations
SUB R0, R0, R1
JZ 100
JMP 80
.org 100
OUT R2
JMP 300
.org 180
LDM R5, 0
LDM R6, 1
SUB R5, R5, R6       # destroys N, C, Z
INC R7               # counts the interrupts
RTI
.org 300
HLT