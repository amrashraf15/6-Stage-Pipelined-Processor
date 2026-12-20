# Expected final state:
#   R0..R7 = 00000005 00000001 FFFFFFFC 00000000 00000014 0000001A 00000001 00000000
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 0000001A, 00000001
.org 0
10
.org 10
LDM R0, 5
LDM R1, 1
LDM R7, 0
CMP R0, R0           # Z=1
JZ 100               # taken, clears Z
LDM R7, 1
JMP 380
.org 100
JZ 380               # Z was cleared: must NOT be taken
SETC
JC 180               # taken, clears C
LDM R7, 2
JMP 380
.org 180
JC 380               # C was cleared: must NOT be taken
SUB R2, R1, R0       # 1 - 5: N=1, borrow C=1
JN 200               # taken, clears N only
LDM R7, 3
JMP 380
.org 200
JN 380               # N was cleared: must NOT be taken
JC 280               # C is still 1: taken
LDM R7, 4
JMP 380
.org 280
CMP R1, R0           # 1 < 5: C=1
JC 2C0               # less-than: taken
LDM R7, 5
JMP 380
.org 2C0
LDM R3, 4
LDM R4, 0
JMP 300
.org 300
ADD R4, R4, R0       # loop body, 4 iterations
SUB R3, R3, R1
JZ 340
JMP 300
.org 340
CALL 400
ADD R6, R6, R1
OUT R5
OUT R6
JMP 3C0
.org 380
HLT                  # failure stop (R7 holds the failure code)
.org 3C0
HLT                  # success stop
.org 400
ADD R5, R5, R0
CALL 440
ADD R5, R5, R1
RET
.org 440
ADD R5, R5, R4
RET