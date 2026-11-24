"""Builds <set>_<split>.wav (16 kHz mono) and .ref.txt from MUSCAT and FLEURS: build.py <bench folder>."""
import sys,os,json,random,csv,numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly
from math import gcd
root=sys.argv[1]; data,out=f'{root}/data',f'{root}/sets'; os.makedirs(out,exist_ok=True); SR=16000; LIMIT=240
def load(p):
    r,x=wavfile.read(p); x=x.astype(np.float32)/(32768 if x.dtype==np.int16 else 1)
    if x.ndim>1: x=x.mean(1)
    g=gcd(r,SR); x=resample_poly(x,SR//g,r//g) if r!=SR else x
    return x/max(1e-6,np.percentile(np.abs(x),99.5))*0.4
def trim(x):
    h=320; n=len(x)//h; e=np.sqrt((x[:n*h].reshape(n,h)**2).mean(1)); on=np.where(e>max(0.01,e.max()*0.06))[0]
    return x[max(0,on[0]-3)*h:min(n,on[-1]+4)*h] if len(on) else x
def floor(x):
    h=320; n=len(x)//h; e=np.sqrt((x[:n*h].reshape(n,h)**2).mean(1)); return float(np.percentile(e,5))
def write(name,segs,gap,rng):
    parts,ref,t=[],[],0
    for lid,text,x in segs:
        g=rng.uniform(*gap); f=min(floor(x),0.01)
        noise=np.random.default_rng(rng.randrange(1<<30)).normal(0,max(f,2e-4),int(g*SR)).astype(np.float32)
        if t+len(x)/SR+g>LIMIT: break
        parts+=[x,noise]; t+=len(x)/SR+g; ref.append(f'{lid}: {text}')
    y=np.concatenate(parts); wavfile.write(f'{out}/{name}.wav',SR,(np.clip(y,-1,1)*32767).astype(np.int16))
    open(f'{out}/{name}.ref.txt','w').write('\n'.join(ref)+'\n'); print(name,round(t),'s',len(ref),'segments')
rows=json.load(open(f'{data}/muscat/rows.json'))
for cl in ('en-de','en-tr'):
    r=[x for x in rows if x['conv']==cl]; h=len(r)//2
    for split,part in(('tune',r[:h]),('test',r[h:])):
        rng=random.Random(f'{cl}{split}')
        write(f'muscat_{cl[3:]}_{split}',[(x['lid'],x['text'],load(f"{data}/muscat/{x['file']}")) for x in part],(0.1,0.9),rng)
def fl(l):
    seen,o={},[]
    for c in csv.reader(open(f'{data}/fleurs/{l}/dev.tsv'),delimiter='\t',quoting=csv.QUOTE_NONE):
        p=f'{data}/fleurs/{l}/dev/{c[1]}'
        if c[0] not in seen and os.path.exists(p): seen[c[0]]=1;o.append((l,c[2],p))
    random.Random(7).shuffle(o); return o
D,T=fl('de'),fl('tr')
for split,a in(('tune',0),('test',40)):
    for kind,gap in(('inter',(0.8,1.3)),('tight',(0.12,0.3))):
        segs=[]
        for d,t in zip(D[a:a+30],T[a:a+30]): segs+=[(l,x,trim(load(p))) for l,x,p in(d,t)]
        write(f'fleurs_{kind}_{split}',segs,gap,random.Random(kind+split))
