# Expected final state:
#   R0..R7 = 0000FFFF 0000FFFE FFFF0001 0001E01E 0000FFFF 00000000 00000000 0000F00F
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 00000000, FFFF0001, 00000000, 00000F0F, 0001E01E
.org 0
10
.org 10
LDM R0, FFFF         # R0 = 0000FFFF (zero-extended)
IADD R1, R0, FFFF    # imm = -1: 0000FFFF + FFFFFFFF, carry out
LDM R2, 0
NOT R2               # all ones, N=1
INC R2               # wraps to 0, Z=1, carry out
OUT R2
SUB R3, R2, R0       # 0 - FFFF: borrow
OUT R3
CMP R0, R0           # equal: Z=1, no borrow
SUB R4, R0, R2       # FFFF - 0, no borrow
LDM R5, 8000
SHL R5, 11           # 8000 << 17 overflows to 0, C = last bit out
OUT R5
LDM R6, 0F0F
SETC
SHR R6, 0            # shift by 0: R6 and C unchanged
OUT R6
SHR R6, 1F           # shift by 31: C = bit 30
SHL R6, 4
LDM R7, F00F
AND R7, R7, R0       # Z,N only
MOV R2, R7           # no flags
SWAP R2, R3          # no flags
ADD R3, R3, R3       # carry out
OUT R3
JMP 300
.org 300
HLT