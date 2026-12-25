# Finds patches that show the same thing in two shots taken right after each other: real pictures with real, independent noise.
import sys,os,json,time,numpy as np; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from common import *; from scipy import fft as F, ndimage as nd; from multiprocessing import Process
LW=np.array([.299,.587,.114],np.float32)
def bursts():
    R=json.load(open(S+'exif.json')); out=[]; g=0
    for a,b in zip(R,R[1:]):
        dt=b['time']-a['time']
        if a['cam']!=b['cam'] or not 0<dt<8: g+=1
        if a['cam']==b['cam'] and 0<dt<=.9 and all(a[k]==b[k] for k in('iso','exp','f','mm','w','h','o')) and a['soft']==b['soft'] and not a['soft'].startswith('Snap'): out.append((a,b,g))
    return out
def pc(a,b,win):  # shift s so that b(x+s) looks like a(x); phase correlation
    A=F.rfft2((a-a.mean())*win);B=F.rfft2((b-b.mean())*win); X=np.conj(A)*B; X/=np.abs(X)+1e-3*np.abs(X).mean()+1e-9
    n=a.shape[0]; fy=F.fftfreq(n)[:,None]; fx=F.rfftfreq(n)[None]; c=F.irfft2(X*np.exp(-(fy**2+fx**2)*40),s=a.shape); i=int(c.argmax()); y,x=divmod(i,n); return (y+n//2)%n-n//2,(x+n//2)%n-n//2,float(c.max()/(c.std()+1e-9))
def fshift(p,dy,dx,taper):  # p(y+dy, x+dx) without any softening
    m=p.mean((0,1),keepdims=True); P=F.rfft2((p-m)*taper[...,None],axes=(0,1)); n=p.shape[0]
    return F.irfft2(P*np.exp(2j*np.pi*(F.fftfreq(n)[:,None]*dy+F.rfftfreq(n)[None]*dx))[...,None],s=p.shape[:2],axes=(0,1))+m
def down(y,k): h,w=y.shape; return y[:h//k*k,:w//k*k].reshape(h//k,k,w//k,k).mean((1,3))
H128=np.outer(np.hanning(128),np.hanning(128)); H256=np.outer(np.hanning(256),np.hanning(256)); t=np.ones(192); r=np.arange(20); t[:20]=.5-.5*np.cos(np.pi*(r+.5)/20); t[-20:]=t[:20][::-1]; T192=np.outer(t,t).astype(np.float32)
yy,xx=np.mgrid[0:128,0:128].astype(np.float32); PL=np.stack([np.ones(16384),xx.ravel()/64-1,yy.ravel()/64-1],1); PI=np.linalg.pinv(PL)
def work(k,n,todo,limit):
    read=Reader(); rng=np.random.default_rng(k); meta=[];last=(None,None); f0=open(S+f'pairs_{k}.bin','wb')
    for j,(a,b,g) in enumerate(todo[k::n]):
        A=last[1] if last[0]==a['path'] else read(a['path']); B=read(b['path']); last=(b['path'],B)
        if A is None or B is None or A.shape!=B.shape: continue
        Ya=A.astype(np.float32)@LW; Yb=B.astype(np.float32)@LW; h,w=Ya.shape; a8,b8=down(Ya,8),down(Yb,8); m=min(a8.shape); W=np.outer(np.hanning(m),np.hanning(m)); ox=(a8.shape[1]-m)//2; oy=(a8.shape[0]-m)//2
        gy,gx,_=pc(a8[oy:oy+m,ox:ox+m],b8[oy:oy+m,ox:ox+m],W); gy*=8;gx*=8; a4,b4=down(Ya,4),down(Yb,4)
        tex=np.hypot(nd.sobel(a4,0),nd.sobel(a4,1)); tex=nd.uniform_filter(tex,48); pts=[(rng.integers(300,h-300),rng.integers(300,w-300)) for _ in range(420)]; v=np.array([tex[y//4,x//4] for y,x in pts]); order=np.argsort(-v); pick=[pts[i] for i in np.concatenate([order[:150:2],rng.choice(order[150:],35,replace=False)])]
        got=0
        for cy,cx in pick:
            if got>=limit: break
            sy,sx=gy,gx; ok=True
            y4,x4=cy//4-64,cx//4-64; v4,u4=y4+sy//4,x4+sx//4
            if min(y4,x4,v4,u4)<0 or max(y4,v4)+128>a4.shape[0] or max(x4,u4)+128>a4.shape[1]: continue
            dy,dx,q=pc(a4[y4:y4+128,x4:x4+128],b4[v4:v4+128,u4:u4+128],H128); sy=(sy//4+dy)*4; sx=(sx//4+dx)*4
            def cut(Y,y,x,s): return Y[y-s//2:y+s//2,x-s//2:x+s//2]
            if not(140<cy+sy<h-140 and 140<cx+sx<w-140): continue
            dy,dx,q=pc(cut(Ya,cy,cx,256),cut(Yb,cy+sy,cx+sx,256),H256); sy+=dy; sx+=dx
            if q<6 or not(110<cy+sy<h-110 and 110<cx+sx<w-110): continue
            p=cut(Ya,cy,cx,192); q2=cut(Yb,cy+sy,cx+sx,192); ps,qs=nd.gaussian_filter(p,1.3),nd.gaussian_filter(q2,1.3); M=(ps+qs)/2; Gy,Gx=np.gradient(M); D=ps-qs; c=slice(24,168); Gy,Gx,D=Gy[c,c],Gx[c,c],D[c,c]-D[c,c].mean()
            N=np.array([[np.sum(Gy*Gy),np.sum(Gy*Gx)],[np.sum(Gy*Gx),np.sum(Gx*Gx)]]); e=np.linalg.eigvalsh(N)[0]/Gy.size
            d=np.linalg.solve(N+np.eye(2)*.02*Gy.size,[np.sum(Gy*D),np.sum(Gx*D)]) if e>.02 else np.zeros(2)
            if abs(d).max()>1.2: continue
            pa=cut(A,cy,cx,192).astype(np.float32); pb=cut(B,cy+sy,cx+sx,192).astype(np.float32); z=slice(32,160)
            tb=fshift(pb,d[0],d[1],T192)[z,z]; ta=fshift(pa,-d[0],-d[1],T192)[z,z]; a0,b0=pa[z,z],pb[z,z]
            R=a0-tb; C=PI@R.reshape(-1,3); plane=(PL@C).reshape(128,128,3); R=R-plane
            if abs(C).max()>6: continue
            rl=R@LW; s=nd.gaussian_filter(rl,2.5)[4:-4,4:-4]; mad=1.4826*np.median(np.abs(s-np.median(s)))+.05; g2=nd.gaussian_filter(np.hypot(*np.gradient(nd.gaussian_filter((a0+tb)@LW/2,1.2))),2.5)[4:-4,4:-4]
            if np.abs(s).max()/mad>5.6 or np.corrcoef(np.abs(s).ravel(),g2.ravel())[0,1]>.33: continue
            sig=float(R.std()/2**.5)
            if not .2<sig<16: continue
            C2=PI@(b0-ta).reshape(-1,3); p2=(PL@C2).reshape(128,128,3)
            f=lambda x:np.clip(np.rint(x),0,255).astype(np.uint8)
            f0.write(np.stack([a0.astype(np.uint8),f(tb+plane),b0.astype(np.uint8),f(ta+p2)]).tobytes()); meta.append((a['iso'],float((a0@LW).mean()),float(g2.mean()),sig,g,a['cam']=='ILCE-6700')); got+=1
        if j%40==0: print(k,j,len(meta),flush=True)
    f0.close(); np.save(S+f'pairs_{k}_meta.npy',np.array(meta,np.float32))
if __name__=='__main__':
    P=bursts(); hi=[p for p in P if p[0]['iso']>400]; lo=[p for p in P if p[0]['iso']<=400]; todo=hi+lo[::max(len(lo)//150,1)]; np.random.default_rng(5).shuffle(todo)
    if len(sys.argv)>1: todo=todo[:int(sys.argv[1])]
    n=5; t=time.time(); q=[Process(target=work,args=(k,n,todo,26)) for k in range(n)]; [p.start() for p in q]; [p.join() for p in q]
    a=[np.load(S+f'pairs_{k}_meta.npy') for k in range(n)]; m=np.concatenate(a); print(f'{len(todo)} pairs of shots, {len(m)} patches in {time.time()-t:.0f} s; noise by ISO:',{int(i):round(float(np.median(m[m[:,0]==i,3])),2) for i in np.unique(m[:,0]) if (m[:,0]==i).sum()>40})
