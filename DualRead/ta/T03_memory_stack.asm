# Expected final state:
#   R0..R7 = 00000602 00000033 00000022 00000022 00000011 00000011 00000022 00000033
#   Z N C  = 0 0 0      SP = 00000FFF
#   OUT.PORT sequence = 00000033, 00000022, 00000022
#   Memory = M[600]=11, M[601]=22, M[602]=33, M[603]=33, M[606]=11
.org 0
10
.org 10
LDM R0, 600
LDM R1, 11
LDM R2, 22
LDM R3, 33
STD R1, 0(R0)
STD R2, 1(R0)
STD R3, 2(R0)
LDD R4, 0(R0)
ADD R5, R4, R4       # load-use, distance 1
LDD R6, 1(R0)
NOP
ADD R7, R6, R4       # load-use, distance 2
STD R7, 3(R0)
LDD R1, 3(R0)        # store then load, same address
OUT R1
IADD R0, R0, 2       # R0 = 602
LDD R2, FFFF(R0)     # offset -1 from 602 = 601
OUT R2
PUSH R1              # 33
PUSH R2              # 22
PUSH R4              # 11
POP R5
POP R6
POP R7               # LIFO: R5=11, R6=22, R7=33
STD R5, 4(R0)
LDD R3, 4(R0)
ADD R3, R3, R3       # load-use then ALU
OUT R3
JMP 300
.org 300
HLT

# --- Expected trace (architectural, one line per executed instruction; flags after each) ---
#  1  LDM R0, 600            R0=00000600                        ZNC=000
#  2  LDM R1, 11             R1=00000011                        ZNC=000
#  3  LDM R2, 22             R2=00000022                        ZNC=000
#  4  LDM R3, 33             R3=00000033                        ZNC=000
#  5  STD R1, 0(R0)          -                                  ZNC=000
#  6  STD R2, 1(R0)          -                                  ZNC=000
#  7  STD R3, 2(R0)          -                                  ZNC=000
#  8  LDD R4, 0(R0)          R4=00000011                        ZNC=000
#  9  ADD R5, R4, R4         R5=00000022                        ZNC=000
# 10  LDD R6, 1(R0)          R6=00000022                        ZNC=000
# 11  NOP                    -                                  ZNC=000
# 12  ADD R7, R6, R4         R7=00000033                        ZNC=000
# 13  STD R7, 3(R0)          -                                  ZNC=000
# 14  LDD R1, 3(R0)          R1=00000033                        ZNC=000
# 15  OUT R1                 OUT.PORT=00000033                  ZNC=000
# 16  IADD R0, R0, 2         R0=00000602                        ZNC=000
# 17  LDD R2, FFFF(R0)       -                                  ZNC=000
# 18  OUT R2                 OUT.PORT=00000022                  ZNC=000
# 19  PUSH R1                -                                  ZNC=000
# 20  PUSH R2                -                                  ZNC=000
# 21  PUSH R4                -                                  ZNC=000
# 22  POP R5                 R5=00000011                        ZNC=000
# 23  POP R6                 -                                  ZNC=000
# 24  POP R7                 -                                  ZNC=000
# 25  STD R5, 4(R0)          -                                  ZNC=000
# 26  LDD R3, 4(R0)          R3=00000011                        ZNC=000
# 27  ADD R3, R3, R3         R3=00000022                        ZNC=000
# 28  OUT R3                 OUT.PORT=00000022                  ZNC=000
# 29  JMP 300                -                                  ZNC=000
