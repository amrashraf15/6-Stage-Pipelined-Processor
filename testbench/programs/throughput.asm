# No control or data-port conflicts. Both independent and dependent ALU ops.
.ORG 0
100
.ORG 100
NOP
SETC
LDM R1, 5
LDM R2, A
LDM R7, 1
ADD R3, R1, R2
MOV R4, R3
INC R4
NOT R4
AND R5, R4, R2
SUB R6, R5, R7
IADD R6, R6, -1
OUT R6
HLT
