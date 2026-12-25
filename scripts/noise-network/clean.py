# Sharp, almost noise-free patches from ISO 100 photos: half of them as they are, half made smaller, which removes the last noise.
import sys,os,json,time,numpy as np; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from common import *; from PIL import Image; from multiprocessing import Process; from scipy import ndimage as nd
def work(k,n,L):
    read=Reader(); rng=np.random.default_rng(100+k); out=[]
    for x in L[k::n]:
        a=read(x['path']); 
        if a is None: continue
        h,w,_=a.shape; y=a[...,1].astype(np.float32); c=y[:h//4*4,:w//4*4]; f=np.abs(np.diff(c,axis=1))[:,::2][:h//4*4]; t=f.reshape(h//4,4,-1)[:,:,:w//4*2//2*2].mean(1); t=t.reshape(h//4,-1,2).mean(2)
        g=nd.uniform_filter(t,48); pts=[(rng.integers(0,h-420),rng.integers(0,w-420)) for _ in range(160)]; v=[g[min((p+200)//4,g.shape[0]-1),min((q+200)//4,g.shape[1]-1)] for p,q in pts]; o=np.argsort(v)[::-1]
        for i in list(o[:40:4])+list(rng.choice(o[40:],4,replace=False)):
            p,q=pts[i]
            if rng.random()<.5: out.append(a[p:p+160,q:q+160])
            else:
                s=int(160*rng.uniform(1.4,2.6)); out.append(np.asarray(Image.fromarray(a[p:p+s,q:q+s]).resize((160,160),Image.LANCZOS)))
    np.save(S+f'clean_{k}.npy',np.stack(out))
if __name__=='__main__':
    R=[x for x in json.load(open(S+'exif.json')) if x['cam']=='ILCE-6700' and x['iso']<=125 and x['soft'].startswith('ILCE')]; L=R[::max(len(R)//560,1)][:560]; t=time.time(); q=[Process(target=work,args=(k,4,L)) for k in range(4)]; [p.start() for p in q]; [p.join() for p in q]; print(len(L),'photos',sum(len(np.load(S+f'clean_{k}.npy',mmap_mode='r')) for k in range(4)),'patches',round(time.time()-t),'s')
