"""Run from the project root. Only temporary simulation copies receive observers."""
from pathlib import Path
import sys, re, subprocess as sp, argparse, shutil, os
from concurrent.futures import ThreadPoolExecutor
from assembler.assembler import assemble_program

ROOT = Path(__file__).resolve().parent
os.chdir(ROOT)
D = ROOT / 'ta_work'
def execute(cmd):
    p=sp.run(cmd,cwd=D,capture_output=True,text=True,errors='replace',timeout=150)
    s=p.stdout+p.stderr
    if p.returncode or re.search(r'\*\* (?:Error|Failure|Fatal):',s):
        raise RuntimeError(s[-2400:])
    return s

def prepare():
    D.mkdir(exist_ok=True)
    files=[]
    for name in Path('src/sources.txt').read_text().split():
        f=Path(name)
        s=f.read_text()
        extra=''
        if f.name=='processor_top.vhd':
            extra=Path('ta/probe.vhd.inc').read_text()
        elif f.name=='register_file.vhd':
            extra='''process(clk) begin
                if falling_edge(clk) and rst='0' then
                    report "TA_REG " & '''+' & " " & '.join('to_hstring(q_regs(%d))'%i for i in range(8))+''';
                end if;
            end process;'''
        elif f.name=='unified_memory.vhd':
            extra='''process
                variable addr : natural;
            begin
                wait until rising_edge(clk) and write_enable='1';
                addr := to_integer(address);
                wait for 1 ns;
                report "TA_MEM " & to_hstring(to_unsigned(addr,12)) & " " & to_hstring(memory(addr));
            end process;'''
        if extra:
            k=s.rindex('end architecture')
            s=s[:k]+extra+'\n'+s[k:]
        (D/f.name).write_text(s)
        files.append(f.name)
    for unit in ('control_check','alu_check'):
        shutil.copy('ta/'+unit+'.vhd',D)
        files.append(unit+'.vhd')
    shutil.copy('ta/ta_tb.vhd',D)
    files.append('ta_tb.vhd')
    if args.ghdl:
        execute([args.ghdl,'-a','--std=08',*files])
    else:
        if not (D/'work').exists(): execute(['vlib','work'])
        execute(['vcom','-2008',*files])

    for unit,marker in [('control_check','PASS control table'),('alu_check','PASS ALU checks 2037')]:
        if args.ghdl:
            output=execute([args.ghdl,'-r','--std=08',unit,'--assert-level=error'])
        else:
            output=execute(['vsim','-c','work.'+unit,'-do','run -all; quit -f'])
        if marker not in output: raise RuntimeError(output[-1500:])
        print(marker)

def check(case):
    path,mode=case
    tag=path.name[:3] if not args.custom else 'NEW'
    key=tag+'_'+mode
    src=path.read_text(encoding='utf-8-sig')
    image=assemble_program(src.splitlines())
    (D/(key+'.mem')).write_text('\n'.join(image)+'\n')
    opts=['-gMEMORY_FILE='+key+'.mem','-gTEST_ID='+tag,'-gDYNAMIC_PREDICTION='+mode,'-gIRQ_CYCLE='+str(args.irq)]
    if args.ghdl:
        log=execute([args.ghdl,'-r','--std=08','ta_tb',*opts,'--assert-level=error'])
    else:
        cmd=['vsim','-onfinish','stop','-voptargs=+acc',*opts,'work.ta_tb']
        if args.wave:
            (D/'show.do').write_text(' '.join(cmd)+'\nset processor_testbench ta_tb\nview wave\ndo ../testbench/waveforms/wave.do\nrun -all\nwave zoom full\n')
            sp.Popen(['vsim','-do','show.do'],cwd=D)
            return True,'Wave requested for '+key
        log=execute(['vsim','-c','-onfinish','exit',*opts,'work.ta_tb','-do','run -all; quit -f'])
    (D/(key+'.log')).write_text(log)
    def read(k): return re.findall(r'TA_'+k+r' +([0-9A-FXU ]+)',log,re.I)
    halts=read('HALT')
    if not halts or 'TA_DONE' not in log: raise RuntimeError(log[-800:])
    fails=[]
    def compare(k,actual,expected):
        if actual!=expected: fails.append(f'{k} {actual} expected {expected}')
    rows=read('REG')
    regs=rows[-1].split()
    outs=read('OUT')
    ram=dict(x.split() for x in read('MEM'))
    pc,cycles,count,flags,sptr,out=halts[-1].split()
    if not args.custom:
        if "TA_CPI cycles="+cycles+" instructions="+count+" " not in log: fails.append("counter disagreement")
        def field(pattern): return re.search(pattern,src).group(1)
        repeat=2 if tag=='T07' else 1
        compare('halts',len(halts),repeat)
        expected_regs=field(r'R0\.\.R7\s*= *([^\n]+)').split()
        expected_out=field(r'OUT.PORT sequence *= *([^\n]+)').replace(',','').split()
        z,n,c=map(int,field(r'Z N C\s*= *([01] [01] [01])').split())
        expected_pc={'T04':'3C0','T05':'3C0','T07':'100'}.get(tag,'300')
        compare('OUT sequence',outs,expected_out*repeat)
        for section in log.split('TA_HALT ')[1:]:
            p,t,i,f,sp_,o=section.splitlines()[0].split()
            compare('HLT',p,expected_pc.zfill(8))
            compare('CCR',f,str(z+2*n+4*c))
            compare('SP',sp_,'00000FFF')
            compare('OUT held',o,expected_out[-1])
            held=re.findall(r'TA_REG +([0-9A-FXU ]+)',section.split('TA_RESET')[0])
            if not held: fails.append('missing register sample')
            for row in set(held):
                compare('halted registers',row.split(),expected_regs)
        compare('registers',regs,expected_regs)
        for a,v in re.findall(r'M\[([0-9A-F]+)\]=([0-9A-F]+)',src.split('.org')[0]):
            compare('M['+a+']',ram.get(a),v.zfill(8))
        if tag.startswith('C'): compare('instructions',count,field(r'before the final HLT = (\d+)'))
    label='MEASURED' if args.custom else 'FAIL' if fails else 'PASS'
    result=f'{key:10} {label} HLT={pc} cycles={cycles} instructions={count} CPI={int(cycles)/int(count) if int(count) else 0:.4f} CCR={flags} OUT={",".join(outs)}'
    return not fails,result+(' | '+' | '.join(dict.fromkeys(fails)) if fails else '')

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--ghdl',nargs='?',const='ghdl')
    p.add_argument('--wave',action='store_true')
    p.add_argument('--case')
    p.add_argument('--custom',type=Path)
    p.add_argument('--both',action='store_true')
    p.add_argument('--irq',type=int,default=100)
    args=p.parse_args()
    paths=[args.custom] if args.custom else sorted(Path('ta').glob((args.case or '[CT]??')+'_*.asm'))
    if not paths or (args.wave and (len(paths)!=1 or args.both or args.ghdl)): p.error('Select one case for a ModelSim wave')
    prepare()
    cases=[(path,m) for m in (['false','true'] if args.both else ['false']) for path in paths]
    with ThreadPoolExecutor(3 if args.ghdl else 1) as pool:
        results=list(pool.map(check,cases))
    for ok,s in results: print(s)
    sys.exit(int(not all(ok for ok,s in results)))
