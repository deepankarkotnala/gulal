# Per-preset correction, linear in its unknowns so it can be solved directly at import time.
import sys;sys.path.insert(0,'.');f,opt=sys.argv[1],tuple(sys.argv[2].split(','));sys.argv=['x']
from fit1 import *
torch.set_num_threads(4)
def basis(o,NL,NZ):
    # o: model output in OKLab. Columns for dL, and for (da,db)
    L=np.clip(o[:,0],0,1);C=np.hypot(o[:,1],o[:,2]);h=(np.arctan2(o[:,2],o[:,1])/(2*np.pi))%1
    def hat(x,n):
        q=np.clip(x,0,1)*(n-1);i=np.minimum(q.astype(int),n-2);t=q-i;M=np.zeros((len(x),n));M[np.arange(len(x)),i]=1-t;M[np.arange(len(x)),i+1]=t;return M
    c=np.array([27,58,100,142,195,256,302,345.])/360;W=np.zeros((len(L),8))
    for k in range(8):
        n=c[(k+1)%8];sp=(n-c[k])%1;d=(h-c[k])%1;m=d<sp;t=d[m]/sp;t=t*t*(3-2*t);W[m,k]+=1-t;W[m,(k+1)%8]+=t
    Z=hat(L,NZ);WZ=(W[:,:,None]*Z[:,None,:]).reshape(len(L),-1);g=1-np.exp(-C/.05)
    BL=np.concatenate([hat(L,NL),WZ*g[:,None]],1)
    T1=hat(L,NL);a,b=o[:,1:2],o[:,2:3];z=np.zeros_like(T1)
    Bab=np.concatenate([np.concatenate([T1,z,WZ*a,WZ*-b],1),np.concatenate([z,T1,WZ*b,WZ*a],1)],0)
    return BL,Bab
def smooth(n):
    D=np.zeros((n-2,n))
    for i in range(n-2):D[i,i:i+3]=[1,-2,1]
    return D.T@D
def solve(o,y,NL,NZ,lt,lb):
    BL,Bab=basis(o,NL,NZ);n=len(o);nb=8*NZ;w=np.ones(n)
    RL=np.zeros((NL+nb,)*2);RL[:NL,:NL]=smooth(NL)*lt*20+np.eye(NL)*lt*.05;RL[NL:,NL:]=np.eye(nb)*lb
    Ra=np.zeros((2*NL+2*nb,)*2);Ra[:NL,:NL]=Ra[NL:2*NL,NL:2*NL]=RL[:NL,:NL];Ra[2*NL:,2*NL:]=np.eye(2*nb)*lb*.004
    r=y-o
    for _ in range(6):
        s=n;cL=np.linalg.solve((BL*w[:,None]).T@BL/s+RL,(BL*w[:,None]).T@r[:,0]/s);w2=np.r_[w,w]
        ca=np.linalg.solve((Bab*w2[:,None]).T@Bab/s+Ra,(Bab*w2[:,None]).T@np.r_[r[:,1],r[:,2]]/s)
        e=np.sqrt((r[:,0]-BL@cL)**2+4*((np.r_[r[:,1],r[:,2]]-Bab@ca).reshape(2,-1)**2).sum(0));w=1/(1+(e/.03)**2)
    return cL,ca
def app(o,c,NL,NZ):
    BL,Bab=basis(o,NL,NZ);q=(Bab@c[1]).reshape(2,-1);return o+np.stack([BL@c[0],q[0],q[1]],1)
if __name__=='__main__':
    m=LR(opt);m.load_state_dict(torch.load(f),strict=False);D=pickle.load(open('data.pkl','rb'));E=dataset(4000,looks=True);B=stack(E)
    with torch.no_grad():O=lab(m(B).clamp(0,1)).numpy()
    # which half of the picture each sample came from: draw them again with the same generator is fragile, so split by a colour-independent hash of position order
    raw=[dE00(unlab(T(O[i])).numpy(),e['Y']).mean() for i,e in enumerate(E)];lk=np.array([bool(re.search(r'crs:Name="([^"]+)"',e['look'])) for e in E])
    print('model alone: plain %.2f  with Adobe profile %.2f'%(np.mean(np.array(raw)[~lk]),np.mean(np.array(raw)[lk])))
    for NL,NZ,lt,lb in((16,3,3e-5,3e-4),(16,3,1e-5,1e-4)):
        a=[];h=[]
        for i,e in enumerate(E):
            y=lab(T(e['Y'])).numpy();c=solve(O[i],y,NL,NZ,lt,lb);a.append(dE00(unlab(T(app(O[i],c,NL,NZ))).numpy(),e['Y']).mean())
            q=e['side'];c=solve(O[i][q],y[q],NL,NZ,lt,lb);h.append(dE00(unlab(T(app(O[i][~q],c,NL,NZ))).numpy(),e['Y'][~q]).mean())
        a,h=np.array(a),np.array(h);print('NL%d NZ%d lt%g lb%g | whole photo: plain %.2f profile %.2f | fitted on left half, scored on right half: plain %.2f profile %.2f (median %.2f, worst %.1f)'%(NL,NZ,lt,lb,a[~lk].mean(),a[lk].mean(),h[~lk].mean(),h[lk].mean(),np.median(h),h.max()))
