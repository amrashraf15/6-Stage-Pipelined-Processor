# Setup: IN.PORT = 12345678, held constant for the whole run.
# Expected final state:
#   R0..R7 = 00000044 2468ACF1 12345678 EDCBA987 2448A881 12345679 EDCBA987 2468ACF1
#   Z N C  = 0 0 1      SP = 00000FFF
#   OUT.PORT sequence = 2468ACF0, 12345679, DB97530E
.org 0
10
.org 10
LDM R0, 1
LDM R1, 2
ADD R2, R0, R1       # distance 1 and 2
ADD R3, R2, R1
ADD R4, R3, R2
ADD R5, R4, R3
ADD R6, R5, R4
ADD R7, R6, R5
NOP
NOP
ADD R0, R7, R7       # distance 3 from R7
IN R1
ADD R2, R1, R1
OUT R2               # forwarded into OUT
INC R2
SWAP R2, R1
SUB R3, R2, R1       # uses both swapped registers at distance 1
SUB R4, R1, R2
MOV R5, R4
OUT R5
PUSH R3
POP R6
ADD R7, R6, R6       # POP then use
OUT R7
NOT R7
AND R4, R7, R3
JMP 300
.org 300
HLT