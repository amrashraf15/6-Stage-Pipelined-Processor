"""Independent arithmetic/RAW/stack checks with one asynchronous event per selected run.
First run python verify_ta.py --ghdl to build the instrumented library."""
from pathlib import Path
import re, subprocess, sys, random
from assembler.assembler import assemble_program
from concurrent.futures import ThreadPoolExecutor
sim=sys.argv[1] if len(sys.argv)>1 else 'ghdl'
def program(seed):
    rand=random.Random(seed)
    data=[0]*16
    regs=[0]*8
    regs[7]=0xC00
    asm=['.org 0','10','F00','.org 10','LDM R7, C00']
    out=[]
    def write(line): asm.append(line)
    stack=[]
    for n in range(1000):
        d,a,b=[rand.randrange(6) for i in range(3)]
        op=rand.choice('LDM ADD SUB MOV IADD SHL SHR AND NOT INC PUSH POP SWAP SWAP STD LDD LDD ADD OUT'.split())
        i=rand.randrange(16)
        if op=='POP' and not stack: op='PUSH'
        if op in ['ADD','SUB','AND']:
            write(f'{op} R{d}, R{a}, R{b}')
            regs[d]={'ADD':regs[a]+regs[b],'SUB':regs[a]-regs[b],'AND':regs[a]&regs[b]}[op]
        elif op in ['LDM','IADD']:
            v=rand.randrange(65536)
            if op=='LDM':
                write(f'LDM R{d}, {v:X}');regs[d]=v
            else:
                write(f'IADD R{d}, R{a}, {v:X}');regs[d]=regs[a]+(v if v<32768 else v-65536)
        elif op in ['SHL','SHR']:
            k=rand.randrange(32)
            write(f'{op} R{d}, {k:X}')
            regs[d]=regs[d]<<k if op=='SHL' else regs[d]>>k
        elif op in ['MOV','SWAP']:
            write(f'{op} R{d}, R{a}')
            if op=='SWAP':regs[d],regs[a]=regs[a],regs[d]
            else:regs[d]=regs[a]
        elif op in ['LDD','STD']:
            write(f'{op} R{d}, {i:X}(R7)')
            if op=='LDD':regs[d]=data[i]
            else:data[i]=regs[d]
        else:
            write(f'{op} R{d}')
            if op=='INC':regs[d]+=1
            if op=='NOT':regs[d]=~regs[d]
            if op=='PUSH':stack.append(regs[d])
            if op=='POP':regs[d]=stack.pop()
            if op=='OUT':out.append(regs[d])
        regs[d]&=0xffffffff
    for i in range(8):
        write(f'OUT R{i}');out.append(regs[i])
    asm += ['HLT','.org F00','INC R6','RTI']
    Path(f'ta_work/random{seed}.mem').write_text('\n'.join(assemble_program(asm))+'\n')
    return out,len(stack)
def run(job):
    seed,irq,mode=job
    exp,depth=vectors[seed]
    exp=exp.copy()
    if irq:exp[-2]=1
    cmd=[sim,'-r','--std=08','ta_tb',f'-gMEMORY_FILE=random{seed}.mem','-gTEST_ID='+('T06' if irq else 'NEW'),'-gDYNAMIC_PREDICTION='+mode,'-gIRQ_CYCLE='+str(irq),'--assert-level=error']
    log=subprocess.check_output(cmd,cwd='ta_work',text=True,timeout=30)
    actual=[int(x,16) for x in re.findall('TA_OUT ([0-9A-F]+)',log)]
    assert actual==exp,(job,actual,exp)
    h=re.search('TA_HALT (.*)',log)[1].split()
    assert int(h[2])==1009+(2 if irq else 0) and int(h[4],16)==4095-depth,(job,h)
    return True
vectors={i:program(i) for i in range(5)}
jobs=[(i,offset,m) for i in vectors for offset in (0,11+3*i,155+i) for m in ['false','true']]
with ThreadPoolExecutor(3) as pool:
    print('PASS randomized CPU runs',sum(pool.map(run,jobs)))
