"""Compile static revisions in separate projects. No QSF edits or seed sweeps."""
from pathlib import Path
import argparse, csv, re, shutil, subprocess, sys
root=Path(__file__).resolve().parent
fields={'ALMs':'Logic utilization.*?ALMs.*?', 'registers':'Total registers',
        'memory_bits':'Total block memory bits', 'DSPs':'Total DSP Blocks'}
def number(s,label):
    m=re.search(r'^\s*'+label+r'\s*:\s*([\d,]+)',s,re.I|re.M)
    return int(m[1].replace(',','')) if m else None

def inspect(directory,rev):
    reports=directory/'output_files'
    summary=reports/(rev+'.fit.summary')
    if not summary.is_file():raise RuntimeError('No Fitter summary found. Open Compilation Report and check the build.')
    s=summary.read_text(errors='replace')
    row={key:number(s,label) for key,label in fields.items()}
    row['sof']=(reports/(rev+'.sof')).is_file()
    row['review']='Check Fitter RAM and timing' if row['memory_bits']==131072 and row['DSPs']==0 and row['sof'] and None not in row.values() else 'REVIEW REQUIRED'
    return row

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--quartus',help='Full path to Quartus 16.1 quartus_sh.exe')
    parser.add_argument('--project',choices=['Processor','DualRead','both'],default='both')
    parser.add_argument('--dynamic',action='store_true',help='Build bonus revision instead of static')
    args=parser.parse_args()
    exe=args.quartus or shutil.which('quartus_sh')
    if not exe:
        exe=next((str(p) for p in Path('C:/').glob('intelFPGA*/16.1/quartus/bin*/quartus_sh.exe')),None)
    if not exe:parser.error('Pass --quartus with the path to quartus_sh.exe')
    exe=str(Path(exe).resolve())
    version=subprocess.check_output([exe,'--version'],text=True,errors='replace')
    print(version)
    if not (re.search(r'16\.1\.0\s+Build\s+196\b',version,re.I) and 'lite' in version.lower()):
        parser.error('Select Quartus Prime Lite 16.1.0 Build 196 or compile through the required GUI.')
    rev='processor_dynamic' if args.dynamic else 'processor_static'
    rows=[]
    for project in (['Processor','DualRead'] if args.project=='both' else [args.project]):
        cwd=root/project/'quartus'
        print('Building',project,rev,flush=True)
        try:
            subprocess.run([exe,'--flow','compile','SixStagePipelinedProcessor','-c',rev],cwd=cwd,check=True)
            row=inspect(cwd,rev)
        except (RuntimeError,OSError,subprocess.CalledProcessError) as e:
            print(e)
            row={'review':'BUILD OR SUMMARY ERROR'}
        rows.append(dict(project=project,revision=rev,**row))
    with (root/(rev+'_comparison.csv')).open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=['project','revision',*fields,'sof','review'])
        w.writeheader()
        for r in rows:
            w.writerow(r)
            print(r)
    if any(r['review']!='Check Fitter RAM and timing' for r in rows):sys.exit(1)
if __name__=='__main__':main()
