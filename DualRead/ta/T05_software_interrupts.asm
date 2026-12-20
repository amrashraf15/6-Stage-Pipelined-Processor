# Expected final state:
#   R0..R7 = 00000005 00000005 000000AA 000000BB 00000000 00000000 00000001 00000000
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 00000001, 000000BB
.org 0
10
.org 2
100
.org 3
180
.org 10
LDM R0, 5
LDM R1, 5
CMP R0, R1           # Z=1, N=0, C=0
INT 0                # ISR changes the flags, RTI must restore them
JZ 200               # Z restored: taken
LDM R7, 1
JMP 380
.org 100
LDM R2, AA
SUB R3, R2, R0       # flags: N=0, Z=0, C=0
SUB R3, R0, R2       # flags: N=1, C=1
RTI
.org 180
LDM R3, BB
SUB R4, R3, R3       # Z=1, C=0
RTI
.org 200
SETC
INT 1
JC 280               # C restored to 1: taken
LDM R7, 2
JMP 380
.org 280
INC R6
OUT R6
OUT R3
JMP 3C0
.org 380 
HLT             # failure stop (R7 holds the failure code)
.org 3C0        
HLT             # success stop