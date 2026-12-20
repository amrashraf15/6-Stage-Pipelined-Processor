# Demo image for ModelSim and the Quartus project. All literals are hexadecimal.
.ORG 0
10
80
80
80

.ORG 10
LDM R0, 0
LDM R1, 5
SHL R1, 1
LDM R2, A
CMP R1, R2
JZ 20
LDM R3, BAD
OUT R3
HLT

.ORG 20
SHR R1, 1
STD R1, 100(R0)
LDD R3, 100(R0)
OUT R3
HLT

.ORG 80
RTI
