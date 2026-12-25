import sys,os,re,glob,struct,io,hashlib,warnings,logging
import numpy as np, tifffile, imagecodecs
from PIL import Image
logging.disable(50)
S=os.path.dirname(os.path.abspath(__file__))
exec(open(S+'/dngscan.py').read().split("if __name__")[0])
def rat(t,signed=False):
    ty,c,d=t; e='<'
    f={5:'II',10:'ii'}.get(ty)
    if f: v=struct.unpack(e+f*c,d); return [v[2*i]/(v[2*i+1] or 1) for i in range(c)]
    return list(struct.unpack(e+{3:'H',4:'I',11:'f',12:'d'}[ty]*c,d))
def xmpvals(x):
    v={k:a for k,a in re.findall(r'crs:([A-Za-z0-9_]+)="([^"]*)"',x.split('<crs:Look')[0])}
    for k in ('ToneCurvePV2012','ToneCurvePV2012Red','ToneCurvePV2012Green','ToneCurvePV2012Blue'):
        m=re.search(r'<crs:%s>(.*?)</crs:%s>'%(k,k),x,re.S)
        if m: v[k]=[tuple(float(q) for q in p.split(',')) for p in re.findall(r'<rdf:li>([^<]*)</rdf:li>',m.group(1))]
    return v
def load(p):
    b=open(p,'rb').read(); L=ifds(b); t0=L[0][1]
    info={k:(rat(t0[t]) if t in t0 else None) for k,t in dict(CM=50721,CM2=50722,neutral=50728,BE=50730,FM=50964,ill=50778,curve=50940,HSV=50938,look=50982).items() if t in t0 and t not in(50938,50982)}
    info['prof']=t0.get(50936,(0,0,b''))[2]; info['has']=sorted(x for x in t0 if x>50700)
    raw=None;prev=None
    with tifffile.TiffFile(p) as tf:
        pages=[tf.pages[0]]+list(tf.pages[0].pages)
        for pg in pages:
            sub=pg.tags.get(254).value if 254 in pg.tags else 0; ph=pg.tags[262].value
            if sub==0 and ph==34892:
                raw=pg.asarray(); g=lambda t:pg.tags[t].value if t in pg.tags else None
                info.update(lin=g(50712) is not None,white=g(50717),black=g(50714),crop=(g(50719),g(50720)),bits=pg.tags[258].value,comp=pg.tags[259].value)
                lt=g(50712)
                if lt is not None: raw=np.asarray(lt,dtype=np.float64)[raw]
                info['active']=g(50829)
            if sub==1 and ph==6:
                off=pg.dataoffsets[0]; n=pg.databytecounts[0]; info['icc']=pg.tags.get(34675) is not None; info['pcs']=pg.tags[50970].value if 50970 in pg.tags else None
                prev=np.asarray(Image.open(io.BytesIO(b[off:off+n])).convert('RGB'))
    x=t0[700][2].decode('utf8','replace')
    return raw,prev,info,xmpvals(x),x
if __name__=='__main__':
    seen={}
    for p in sorted(glob.glob(os.environ['PRESETS']+'/**/*.dng',recursive=True)):
        try: raw,prev,i,v,x=load(p)
        except Exception as e: print('ERR',os.path.basename(p),repr(e)[:150]); continue
        h=hashlib.md5(raw.tobytes()).hexdigest()[:6]
        print(os.path.basename(p)[:34].ljust(35),raw.shape,raw.dtype,'max',raw.max(),'W',i['white'],'B',i['black'],'lin',i['lin'],'bits',i['bits'],'prev',prev.shape,'cs',i['pcs'],'crop',i['crop'],'prof',i['prof'][:14],'BE',i.get('BE'),'n',[round(q,3) for q in i.get('neutral') or []],h)
    print([round(q,4) for q in i['CM']],i['ill'],i['has'])
