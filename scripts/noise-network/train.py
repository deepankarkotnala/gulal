import sys,time,glob,threading,queue,json,os; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
import numpy as np, mlx.core as mx, mlx.nn as nn, mlx.optimizers as opt; from net import *; from common import S; from functools import partial; from mlx.utils import tree_map, tree_flatten
STEPS=int(sys.argv[1]); W=int(sys.argv[2]); NAME=sys.argv[3]; rng=np.random.default_rng(11)
P=[np.memmap(f,np.uint8,'r').reshape(-1,4,128,128,3) for f in sorted(glob.glob(S+'pairs_[0-9].bin'))]; M=[np.load(f) for f in sorted(glob.glob(S+'pairs_[0-9]_meta.npy'))]; where=np.array([(i,j) for i,p in enumerate(P) for j in range(len(p))]); meta=np.concatenate(M); C=[np.load(f,mmap_mode='r') for f in sorted(glob.glob(S+'clean_*.npy'))]; cw=np.array([(i,j) for i,p in enumerate(C) for j in range(len(p))])
held=(meta[:,4].astype(int)%13)==0; hi=np.where((meta[:,0]>=640)&~held)[0]; lo=np.where((meta[:,0]<640)&~held)[0]; noisy=hi[(meta[hi,3]>1.5)]; bins=np.clip(meta[noisy,1]//16,0,15).astype(int); by=[noisy[np.abs(bins-b)<=1] for b in range(16)]; cval=cw[::37]; ctr=np.delete(cw,np.arange(0,len(cw),37),0)
def pair(k): i,j=where[k]; return P[i][j]
def spin(a,r): a=np.rot90(a,r%4); return a[:,::-1] if r>=4 else a
def dec(x): return np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4)
def enc(x): x=np.clip(x,0,1); return np.where(x<=.0031308,x*12.92,1.055*x**(1/2.4)-.055)
from scipy import ndimage as nd
def rawnoise(x,rng):   # noise as in a RAW file: more light, more noise; independent per colour until the colours are mixed
    l=dec(x); a=np.exp(rng.uniform(np.log(1.5e-4),np.log(1.2e-2))); n=rng.normal(size=x.shape).astype(np.float32)*np.sqrt(a*l+(a*rng.uniform(.3,1.5))**1.5+1e-9); k=rng.uniform(0,1); m=np.eye(3)*(1-k)+k*np.array([[1.75,-.55,-.2],[-.25,1.55,-.3],[-.02,-.5,1.52]]); n=n@m.T; s=rng.uniform(0,.95)
    if s>.3: q=n.std(); n=nd.gaussian_filter(n,(s,s,0)); n*=q/(n.std()+1e-9)*rng.uniform(.6,1)
    return enc(l+n).astype(np.float32)
def grab(idx,rng): i,j=idx; a=C[i][j]; y,x=rng.integers(0,33,2); return a[y:y+128,x:x+128].astype(np.float32)/255
def example(kind,rng):
    r=rng.integers(8)
    if kind==0:
        q=pair(rng.choice(hi) if rng.random()<.8 else rng.choice(lo)); f=rng.random()<.5; return spin(q[2 if f else 0],r)/255.,spin(q[3 if f else 1],r)/255.,0.
    x=spin(grab(ctr[rng.integers(len(ctr))],rng),r)
    if rng.random()<.35: x=enc(dec(x)*rng.uniform(.12,.7)).astype(np.float32)     # darker scenes, where noise is worst
    if kind==1:
        c=by[int(min(x.mean()*255//16,15))]; c=c if len(c) else noisy; q=pair(rng.choice(c)).astype(np.float32); d=(q[0]-q[1])/360.6 if rng.random()<.5 else (q[2]-q[3])/360.6; y=np.clip(x+spin(d,rng.integers(8))*rng.uniform(.6,1.7),0,1)
    elif kind==2: y=rawnoise(x,rng)
    else: y=x
    return np.rint(y*255)/255,x,1.
KIND=[0]*7+[1]*5+[2]*3+[3]
Q=queue.Queue(24)
def feed(seed):
    r=np.random.default_rng(seed)
    while True: e=[example(k,r) for k in KIND]; Q.put((np.stack([a for a,_,_ in e]).astype(np.float32),np.stack([b for _,b,_ in e]).astype(np.float32),np.array([c for *_,c in e],np.float32)))
for s in range(3): threading.Thread(target=feed,args=(s+1,),daemon=True).start()
net=Net(W); mx.eval(net.parameters()); lr=opt.join_schedules([opt.linear_schedule(1e-5,4e-4,400),opt.cosine_decay(4e-4,STEPS-400,2e-6)],[400]); o=opt.AdamW(lr,weight_decay=1e-4); state=[net.state,o.state]
def loss(m,x,y,s):
    d=x+m(x)-y; a=mx.abs(d); hub=mx.where(a<.03,a*a/.06,a-.015).mean((1,2,3)); cha=mx.sqrt(d*d+1e-6).mean((1,2,3)); g=(mx.abs(d[:,1:]-d[:,:-1]).mean((1,2,3))+mx.abs(d[:,:,1:]-d[:,:,:-1]).mean((1,2,3)))
    return (hub*(1-s)+(cha+.35*g)*s).mean()
@partial(mx.compile,inputs=state,outputs=state)
def step(x,y,s): l,g=nn.value_and_grad(net,loss)(net,x,y,s); g,_=opt.clip_grad_norm(g,1.0); o.update(net,g); return l
ema=tree_map(lambda a:a*1.0,net.trainable_parameters()); run=mx.compile(lambda p,x:(net.update(p),x+net(x))[1])
vi=np.where(held&(meta[:,0]>=1600))[0]; vi=np.random.default_rng(3).choice(vi,min(240,len(vi)),replace=False); VA=np.stack([pair(k)[0] for k in vi])/255.; VB=np.stack([pair(k)[1] for k in vi])/255.
vr=np.random.default_rng(9); SV=[]
for idx in cval[:160]: x=grab(idx,vr); c=np.where(held&(np.abs(meta[:,1]-x.mean()*255)<40)&(meta[:,0]>=1600))[0]; q=pair(vr.choice(c if len(c) else noisy)).astype(np.float32); SV.append((np.clip(x+(q[0]-q[1])/360.6,0,1),x))
SX=np.stack([a for a,_ in SV]).astype(np.float32); SY=np.stack([b for _,b in SV]).astype(np.float32)
def check(p):
    keep=tree_map(lambda a:a,net.trainable_parameters()); net.update(p); f=lambda X:np.concatenate([np.array(mx.clip(mx.array(X[i:i+16].astype(np.float32))+net(mx.array(X[i:i+16].astype(np.float32))),0,1)) for i in range(0,len(X),16)])
    a=f(VA); e0=((VA-VB)**2).mean(); e1=((a-VB)**2).mean(); b=f(SX); ps=lambda e:-10*np.log10(e); L=lambda z:(np.abs(z[:,2:]+z[:,:-2]-2*z[:,1:-1])).mean((1,2,3)); t=np.argsort(-L(SY))[:60]; net.update(keep)
    return f'real noise removed {100*(e0-e1)/(e0/2):.1f} % | known noise {ps(((SX-SY)**2).mean()):.2f} → {ps(((b-SY)**2).mean()):.2f} dB | fine detail kept {100*(L(b)[t].sum()/L(SY)[t].sum()):.1f} % (noisy {100*(L(SX)[t].sum()/L(SY)[t].sum()):.0f} %)'
def save(p,n): mx.savez(S+n,**dict(tree_flatten(p)))
t=time.time(); tot=0; print('start',len(hi),len(lo),len(ctr),'held out',int(held.sum()),flush=True)
for k in range(1,STEPS+1):
    x,y,s=Q.get(); l=step(mx.array(x),mx.array(y),mx.array(s)); mx.eval(l,state); tot+=l.item(); d=min(.999,k/(k+20)); ema=tree_map(lambda a,b:a*d+b*(1-d),ema,net.trainable_parameters()); mx.eval(ema); time.sleep(.02)
    if k%250==0: print(k,f'{tot/250:.5f}',f'{(time.time()-t)/60:.1f} min',flush=True); tot=0
    if k%1000==0 or k==500: print('   ',check(ema),flush=True); save(ema,NAME+'.npz')
save(ema,NAME+'.npz'); print('done',flush=True)
