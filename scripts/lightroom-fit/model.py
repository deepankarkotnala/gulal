import torch, numpy as np, pickle, math, re, sys, time
from scipy.ndimage import gaussian_filter
import os.path
S=os.path.dirname(os.path.abspath(__file__))+'/'
torch.set_default_dtype(torch.float32)
import os
if os.environ.get('DEV','mps')=='mps': torch.set_default_device('mps')
T=lambda a:torch.tensor(np.asarray(a),dtype=torch.float32)
SRGB2XYZ=np.array([[0.4360747,0.3850649,0.1430804],[0.2225045,0.7168786,0.0606169],[0.0139322,0.0971045,0.7141733]])   # D50
PP2XYZ=np.array([[0.7976749,0.1351917,0.0313534],[0.2880402,0.7118741,0.0000857],[0,0,0.8252100]])
s2p=np.linalg.inv(PP2XYZ)@SRGB2XYZ; s2p/=s2p.sum(1,keepdims=True); p2s=np.linalg.inv(s2p)
S2P,P2S=T(s2p),T(p2s); LY=T(PP2XYZ[1]/PP2XYZ[1].sum()); LS=T(SRGB2XYZ[1]/SRGB2XYZ[1].sum())
M1=np.array([[0.4122214708,0.5363325363,0.0514459929],[0.2119034982,0.6806995451,0.1073969566],[0.0883024619,0.2817188376,0.6299787005]])
M2=np.array([[0.2104542553,0.7936177850,-0.0040720468],[1.9779984951,-2.4285922050,0.4505937099],[0.0259040371,0.7827717662,-0.8086757660]])
OK1,OK2=T(M1),T(M2); OK1i,OK2i=T(np.linalg.inv(M1)),T(np.linalg.inv(M2))
cb=lambda x:torch.sign(x)*(x.abs()+1e-9)**(1/3)
lab=lambda c:cb(c@OK1.T)@OK2.T                       # linear sRGB -> OKLab
unlab=lambda l:((l@OK2i.T)**3)@OK1i.T
enc=lambda x:torch.where(x<=0.0031308,12.92*x,1.055*x.clamp(min=0.0031308)**(1/2.4)-0.055)
dec=lambda x:torch.where(x<=0.04045,x/12.92,((x.clamp(min=0.04045)+0.055)/1.055)**2.4)

def adobe_spline(pts):
    X=np.array([p[0] for p in pts])/255.;Y=np.array([p[1] for p in pts])/255.;n=len(X);q=np.arange(1025)/1024.
    if n<2: return q
    s=np.zeros(n);A=X[1]-X[0];B=(Y[1]-Y[0])/A;s[0]=B
    for j in range(2,n):
        C=X[j]-X[j-1];D=(Y[j]-Y[j-1])/C;s[j-1]=(B*C+D*A)/(A+C);A=C;B=D
    s[n-1]=2*B-s[n-2];s[0]=2*s[0]-s[1]
    if n>2:
        E=np.zeros(n);F=np.zeros(n);G=np.zeros(n);F[0]=.5;E[n-1]=.5;G[0]=.75*(s[0]+s[1]);G[n-1]=.75*(s[n-2]+s[n-1])
        for j in range(1,n-1):
            A=(X[j+1]-X[j-1])*2;E[j]=(X[j+1]-X[j])/A;F[j]=(X[j]-X[j-1])/A;G[j]=1.5*s[j]
        for j in range(1,n):
            A=1-F[j-1]*E[j]
            if j!=n-1:F[j]/=A
            G[j]=(G[j]-G[j-1]*E[j])/A
        for j in range(n-2,-1,-1):G[j]-=F[j]*G[j+1]
        s=G
    o=np.zeros_like(q)
    for k,x in enumerate(q):
        if x<=X[0]:o[k]=Y[0]
        elif x>=X[-1]:o[k]=Y[-1]
        else:
            j=np.searchsorted(X,x,side='right');a=X[j]-X[j-1];b=(x-X[j-1])/a;c=(X[j]-x)/a
            o[k]=((Y[j-1]*(2-c+b)+s[j-1]*a*b)*c*c)+((Y[j]*(2-b+c)-s[j]*a*c)*b*b)
    return np.clip(o,0,1)

BANDS=['Red','Orange','Yellow','Green','Aqua','Blue','Purple','Magenta']
KEYS=['IncrementalTemperature','IncrementalTint','ShadowTint','RedHue','RedSaturation','GreenHue','GreenSaturation','BlueHue','BlueSaturation','Exposure2012','Contrast2012','Highlights2012','Shadows2012','Whites2012','Blacks2012','Texture','Clarity2012','Dehaze','Vibrance','Saturation','ParametricShadows','ParametricDarks','ParametricLights','ParametricHighlights','ParametricShadowSplit','ParametricMidtoneSplit','ParametricHighlightSplit','SplitToningShadowHue','SplitToningShadowSaturation','SplitToningHighlightHue','SplitToningHighlightSaturation','SplitToningBalance','ColorGradeMidtoneHue','ColorGradeMidtoneSat','PostCropVignetteAmount']+['HueAdjustment'+b for b in BANDS]+['SaturationAdjustment'+b for b in BANDS]+['LuminanceAdjustment'+b for b in BANDS]
def features(X):
    # same edge-aware maps as Photery's engine
    Yl=np.clip(X@SRGB2XYZ[1],0,None);L=np.cbrt(Yl);D=np.clip(X.min(-1),0,None);sg=max(X.shape[:2])*0.02
    def gf(I,e):
        g=lambda a,s:gaussian_filter(a,s,mode='nearest');m=g(I,sg);v=g((I-m)**2,sg);a=v/(v+e);b=m*(1-a);return g(a,sg*.6)*I+g(b,sg*.6)
    return gf(L,0.0075),gf(D,0.0016)
def dataset(P=3000,seed=0,skip=(),looks=False):
    D=pickle.load(open(S+'data.pkl','rb'));rng=np.random.default_rng(seed);out=[]
    for d in D:
        nm=re.search(r'crs:Name="([^"]+)"',d['look'])
        if d['name'] in skip or (nm and not looks): continue
        h,w,_=d['X'].shape;B,H=features(d['X'].astype(np.float64));yy,xx=np.mgrid[0:h,0:w];r=np.hypot((xx+.5)/w*2-1,(yy+.5)/h*2-1)/2**.5
        ok=np.ones((h,w),bool)
        # leave out pixels on hard edges: a resize difference there says nothing about colour
        L=np.cbrt(d['X']@SRGB2XYZ[1]);gx=np.abs(np.gradient(L)[0])+np.abs(np.gradient(L)[1]);ok&=gx<np.quantile(gx,.75)
        if float(d['v'].get('PostCropVignetteAmount',0))!=0: ok&=r<.45
        idx=np.flatnonzero(ok);idx=rng.choice(idx,P,replace=len(idx)<P)
        g=lambda k:(0. if k in('SplitToningBalance',) else {'ParametricShadowSplit':25,'ParametricMidtoneSplit':50,'ParametricHighlightSplit':75}.get(k,0.))
        def num(k):
            try:return float(d['v'].get(k,g(k)))
            except:return g(k)
        id_=[(0,0),(255,255)]
        e0=np.cbrt(np.clip(d['X']@SRGB2XYZ[1],0,None));pc=np.percentile(B,[1,10,50,90,99])
        out.append(dict(pp=np.float32(d['K'][0,0]!=1),side=(idx%w)<w/2,pc=pc,name=d['name'],X=d['X'].reshape(-1,3)[idx],Y=d['Y'].reshape(-1,3)[idx],B=B.reshape(-1)[idx],H=H.reshape(-1)[idx],v=[num(k) for k in KEYS],
            c=[adobe_spline(d['v'].get(k) or id_) for k in('ToneCurvePV2012','ToneCurvePV2012Red','ToneCurvePV2012Green','ToneCurvePV2012Blue')],look=d['look']))
    return out
def stack(E):
    f=lambda k:T(np.stack([e[k] for e in E]));v=f('v');s={k:v[:,i:i+1] for i,k in enumerate(KEYS)}
    return dict(X=f('X'),Y=f('Y'),B=f('B'),H=f('H'),pp=T(np.array([e['pp'] for e in E])),pc=f('pc'),s=s,C=f('c'),n=len(E))
def interp(tab,x):
    # tab [N,K] or [K]; x [N,P] in 0..1
    K=tab.shape[-1];f=x.clamp(0,1)*(K-1);i=f.detach().floor().clamp(0,K-2).long();t=f-i
    if tab.dim()==1:return tab[i]*(1-t)+tab[i+1]*t
    return torch.gather(tab,1,i)*(1-t)+torch.gather(tab,1,i+1)*t
def dE00(x,y):
    from math import pi
    def L(c):
        X=(c@SRGB2XYZ.T)/np.array([.96422,1,.82521]);f=np.where(X>216/24389,np.cbrt(np.clip(X,1e-9,None)),(24389/27*X+16)/116);return np.stack([116*f[...,1]-16,500*(f[...,0]-f[...,1]),200*(f[...,1]-f[...,2])],-1)
    a,b=L(np.clip(x,0,1)),L(np.clip(y,0,1));C1,C2=np.hypot(a[...,1],a[...,2]),np.hypot(b[...,1],b[...,2]);G=.5*(1-np.sqrt(((C1+C2)/2)**7/(((C1+C2)/2)**7+25**7)))
    a1,a2=a[...,1]*(1+G),b[...,1]*(1+G);C1,C2=np.hypot(a1,a[...,2]),np.hypot(a2,b[...,2]);h1,h2=np.degrees(np.arctan2(a[...,2],a1))%360,np.degrees(np.arctan2(b[...,2],a2))%360
    dL=b[...,0]-a[...,0];dC=C2-C1;dh=h2-h1;dh=np.where(dh>180,dh-360,np.where(dh<-180,dh+360,dh));dh=np.where(C1*C2==0,0,dh);dH=2*np.sqrt(C1*C2)*np.sin(np.radians(dh/2))
    Lm=(a[...,0]+b[...,0])/2;Cm=(C1+C2)/2;hs=h1+h2;hm=np.where(np.abs(h1-h2)>180,np.where(hs<360,(hs+360)/2,(hs-360)/2),hs/2);hm=np.where(C1*C2==0,hs,hm)
    t=1-.17*np.cos(np.radians(hm-30))+.24*np.cos(np.radians(2*hm))+.32*np.cos(np.radians(3*hm+6))-.2*np.cos(np.radians(4*hm-63));SL=1+.015*(Lm-50)**2/np.sqrt(20+(Lm-50)**2);SC=1+.045*Cm;SH=1+.015*Cm*t
    RT=-2*np.sqrt(Cm**7/(Cm**7+25**7))*np.sin(np.radians(60*np.exp(-((hm-275)/25)**2)));return np.sqrt(np.clip((dL/SL)**2+(dC/SC)**2+(dH/SH)**2+RT*(dC/SC)*(dH/SH),0,None))
