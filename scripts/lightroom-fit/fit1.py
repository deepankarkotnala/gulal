import sys; sys.path.insert(0,'.')
from model import *
import torch.nn as nn,os
class LR(nn.Module):
    K=14
    def __init__(m,opt=()):
        super().__init__();P=lambda *s:nn.Parameter(torch.zeros(*s));m.opt=opt
        m.wt=nn.Parameter(T([.35,0.,-.45]));m.wn=nn.Parameter(T([.12,-.18,.12]))
        m.cal=P(6,2,3,2);m.calq=P(6,2,3,2);m.st=P(3);m.hq=P(8);m.vh=nn.Parameter(torch.full((8,2),30/360.));m.vs=nn.Parameter(torch.full((8,2),1.));m.vl=nn.Parameter(torch.full((8,2),.6));m.vw=P(3,6);m.ad=P(5,2,2);m.kap=P(1);m.s2=nn.Parameter(torch.full((2,8),.3));m.pull=P(2);m.balk=nn.Parameter(T([.25]));m.air=nn.Parameter(T([.8,.8,.8,1.]));m.warm=P(8);m.cw=P(3,6);m.ch=nn.Parameter(torch.full((3,2),.35));m.cs=nn.Parameter(torch.full((3,2),.5))
        m.D=P(5,2,m.K);m.mixB=nn.Parameter(T([-1.,2.,2.,-1.,-1.]));m.g=P(5,2);m.expo=nn.Parameter(T([1.,0.]));m.shoulder=P(1)
        m.ks=P(5,2);m.clar=nn.Parameter(T([.5,.4]));m.clS=P(2,6);m.dh=nn.Parameter(T([.5,.45,.6]))
        m.vib=P(2,6);m.sat=nn.Parameter(T([1.,1.]))
        m.cen=nn.Parameter(T([27,58,100,142,195,256,302,345.])/360);m.hh=nn.Parameter(torch.full((8,2),.08));m.hs=nn.Parameter(torch.full((8,2),1.));m.hl=nn.Parameter(torch.full((8,2),.35));m.hw=nn.Parameter(T([0.,-.0]))
        m.par=P(4,2,16);m.cmix=nn.Parameter(T([2.]))
        m.sw=nn.Parameter(torch.linspace(1,-1,8)*.1);m.tw=nn.Parameter(torch.linspace(-1,1,8)*.1);m.samp=nn.Parameter(T([.35,.35,.2]))
    def primaries(m,c,s,pp):
        base=T((PP2XYZ if pp else SRGB2XYZ));W=base.sum(1);uv=lambda v:torch.stack([4*v[...,0],9*v[...,1]],-1)/(v[...,0]+15*v[...,1]+3*v[...,2])[...,None]
        w=uv(W);cols=[]
        for i,k in enumerate(['Red','Green','Blue']):
            h=s[k+'Hue'][:,0]/100;q=s[k+'Saturation'][:,0]/100;d=uv(base[:,i])-w
            a=torch.where(h>=0,h*m.ch[i,0],h*m.ch[i,1]);g=torch.exp(torch.where(q>=0,q*m.cs[i,0],q*m.cs[i,1]))
            # positive hue: red towards yellow, green towards cyan, blue towards magenta (anticlockwise order R-G-B in u'v')
            sgn=m.sgn[i];x=(d[0]*torch.cos(a)-sgn*d[1]*torch.sin(a))*g+w[0];y=(sgn*d[0]*torch.sin(a)+d[1]*torch.cos(a))*g+w[1]
            cols.append(torch.stack([9*x/(4*y),torch.ones_like(x),(12-3*x-20*y)/(4*y)],-1))
        M=torch.stack(cols,-1);k=torch.linalg.solve(M,W[None,:,None].expand(M.shape[0],-1,-1));M=M*k.transpose(1,2)
        if pp: return ((c@S2P.T)@(torch.linalg.inv(base)@M).transpose(1,2))@P2S.T
        return c@(torch.linalg.inv(base)@M).transpose(1,2)
    sgn=[1.,1.,1.]
    def bands(m,h,c=None):
        # h in turns; smooth weights between neighbouring band centres
        c=m.cen if c is None else c;d=(h[...,None]-c)%1;n=torch.roll(c,-1);span=((n-c)%1);w=(1-d/span).clamp(min=0)*(d<span)
        pr=torch.roll(span,1);d2=(c-h[...,None])%1;w=w+(1-d2/pr).clamp(min=0)*(d2<pr)*(d2>0)
        return w*w*(3-2*w)
    def forward(m,B):
        s=B['s'];z=lambda k:s[k]/100;sg=lambda v,p:torch.where(v>=0,v*p[0],v*p[1])
        c=B['X']
        t,n=z('IncrementalTemperature'),z('IncrementalTint')
        c=c*torch.exp(t[...,None]*m.wt+n[...,None]*m.wn)
        if 'calk' in m.opt: pf=B['pp'][:,None,None];c=(1-pf)*m.primaries(c,s,False)+pf*m.primaries(c,s,True)
        elif 'cal2' in m.opt or 'calpp' in m.opt: c=m.primaries(c,s,'calpp' in m.opt)
        A=torch.zeros(B['n'],3,3)
        for i,k in enumerate([] if ('cal2' in m.opt or 'calpp' in m.opt or 'calk' in m.opt) else ['RedHue','RedSaturation','GreenHue','GreenSaturation','BlueHue','BlueSaturation']):
            v=z(k)[...,None];a=torch.where(v>=0,m.cal[i,0],m.cal[i,1])*v+torch.where(v>=0,m.calq[i,0],m.calq[i,1])*v*v   # 3x2, rows sum to zero
            A=A+torch.cat([a,-a.sum(-1,keepdim=True)],-1)
        c=c+c@A.transpose(1,2)
        y=(c@LS).clamp(min=1e-6);c=c*torch.exp(z('ShadowTint')[...,None]*m.st*torch.exp(-y/.15)[...,None])
        c=c@S2P.T
        # exposure and local tone
        if 'colorfirst' in m.opt: c=m.color(c@P2S.T,s,torch.zeros(B['n'],1))@S2P.T
        Y0=(c@LY).clamp(min=1e-6);L=Y0**(1/3);base=B['B']*L/((B['X']@LS).clamp(min=1e-6)**(1/3));base=torch.minimum(base,L*3)
        dz=z('Dehaze');veil=(B['H']).clamp(0,.95)*(Y0/(B['X']@LS).clamp(min=1e-6)).clamp(max=2)
        kp=(dz.clamp(min=0)*m.dh[0]*veil);kp=.7*torch.tanh(kp/.7);c=(c-kp[...,None])/(1-kp[...,None]).clamp(min=.05);w=(-dz).clamp(min=0)*m.dh[1]*(1-m.dh[2]+m.dh[2]*(veil+1e-6)**(m.air[3] if 'dz2' in m.opt else 1.));c=c*(1-w[...,None])+w[...,None]*(m.air[:3] if 'dz2' in m.opt else .8)
        c=c.clamp(min=0);Y1=(c@LY).clamp(min=1e-6);L1=Y1**(1/3);base=(base*L1/L)
        ev=s['Exposure2012']*m.expo[0];gE=2**(ev/3);L1=L1*gE;base=base*gE
        L2=L1;dl=0;ks=0
        for i,k in enumerate(['Contrast2012','Highlights2012','Shadows2012','Whites2012','Blacks2012']):
            v=z(k);mb=torch.sigmoid(m.mixB[i]);q=(mb*base+(1-mb)*L1)
            a=v.abs().clamp(min=1e-6)
            if 'adapt' in m.opt:
                pc=B['pc']*gE;lo,md,hi=pc[:,0:1],pc[:,2:3],pc[:,4:5]
                q=q+m.ad[i,0,0]*(md-.6)+m.ad[i,0,1]*(torch.where(q>md,(q-md)/(hi-md).clamp(min=.1)*.45+.55,.55-(md-q)/(md-lo).clamp(min=.1)*.45)-q)
            for j,on in enumerate([v>0,v<0]):
                amp=torch.where(on,a**torch.exp(m.g[i,j]),torch.zeros_like(a));dl=dl+amp*interp(m.D[i,j],q/1.6)*.5;ks=ks+amp*m.ks[i,j]
        cl=z('Clarity2012');dl=dl+(L1-base)*torch.where(cl>=0,cl*interp(m.clS[0]+m.clar[0],base/1.6),cl*interp(m.clS[1]+m.clar[1],base/1.6))
        N=torch.where(dl<0,L1*torch.exp((dl/L1).clamp(min=-6)),L1+dl);N=torch.where(N>.9,.9+(1.35-.9)*(1-torch.exp(-(N-.9)/(1.35-.9)*torch.exp(m.shoulder)*1.)),N) if 'sh' in m.opt else N
        c=c*gE[...,None]**3*((N/L1)**3)[...,None]
        if 'kap' in m.opt: ks=(1+ks)*((N/L1).clamp(.2,5)**m.kap)-1
        order=m.opt if 'curvefirst' in m.opt else ()
        if 'splitfirst' in m.opt:
            c=m.color(c@P2S.T,s,ks);c=m.split(c,s);return m.curves(c@S2P.T,B)@P2S.T
        if order: c=m.curves(c,B)
        if 'colorfirst' not in m.opt and 'colorlast' not in m.opt: c=m.color(c@P2S.T,s,ks)@S2P.T
        if not order: c=m.curves(c,B)
        if 'colorlast' in m.opt: c=m.split(c@P2S.T,s);return m.color(c,s,ks)
        return m.split(c@P2S.T,s)
    def hc(m): return (T([2.,26.,58.,105.,180.,236.,275.,318.])+T([14.,12.,14.,18.,20.,18.,14.,14.])*torch.tanh(m.hq))/360
    def hsv(m,c,s):
        z=lambda k:s[k]/100;gm='hsvg' in m.opt;srgb='hsvs' in m.opt
        if not srgb:c=c@S2P.T
        c=c.clamp(min=0)
        if gm:c=(c+1e-7)**(1/2.2)
        V=c.max(-1).values;mn=c.min(-1).values;d=(V-mn).clamp(min=1e-6);r,g,b=c.unbind(-1)
        h=torch.where(V==r,((g-b)/d)%6,torch.where(V==g,(b-r)/d+2,(r-g)/d+4))/6;sat=d/V.clamp(min=1e-6);sat=torch.where(V-mn<1e-6,torch.zeros_like(sat),sat)
        W=m.bands(h,m.hc())
        G=lambda k:torch.cat([z(k+b_) for b_ in BANDS],1)[:,None,:];sel=lambda v,p:torch.where(v>=0,v*p[:,0],v*p[:,1])
        qs=sat.clamp(0,1);dh=(W*sel(G('HueAdjustment'),m.vh)).sum(-1)*(1+interp(m.vw[0],qs));ds=(W*sel(G('SaturationAdjustment'),m.vs)).sum(-1)*(1+interp(m.vw[1],qs));dl=(W*sel(G('LuminanceAdjustment'),m.vl)).sum(-1)*(1+interp(m.vw[2],qs))*(1-torch.exp(-qs/.15))
        Y0=c@LY
        h2=((h+dh)%1)*6;s2=(sat*(1+ds).clamp(min=0)).clamp(max=1.);V2=V
        f=lambda n:(lambda k:V2-V2*s2*torch.minimum(torch.minimum(k,4-k),torch.ones_like(k)).clamp(0,1))((n+h2)%6)
        o=torch.stack([f(5),f(3),f(1)],-1)
        if 'hv' not in m.opt: o=o*(Y0/(o@LY).clamp(min=1e-6)).clamp(max=4)[...,None]      # keep brightness when hue or saturation change
        o=o*torch.exp(dl)[...,None]
        if gm:o=o**2.2
        return o if srgb else o@P2S.T
    def color(m,c,s,ks):
        nohsl=any(k in m.opt for k in('hsv','hsvg','hsvs'))
        if nohsl:c=m.hsv(c,s)
        z=lambda k:s[k]/100
        l=lab(c);C=(l[...,1]**2+l[...,2]**2+1e-10).sqrt();h=torch.atan2(l[...,2]+1e-7,l[...,1]+1e-7)/(2*math.pi)%1;W=m.bands(h)
        g=lambda k:torch.cat([z(k+b) for b in BANDS],1)[:,None,:];sel=lambda v,p:torch.where(v>=0,v*p[:,0],v*p[:,1])
        soft=1-torch.exp(-C/.02*torch.exp(m.hw[0]));cw=1-torch.exp(-C/.06*torch.exp(m.hw[1]))
        dh=(W*sel(g('HueAdjustment'),m.hh)).sum(-1);ds=(W*sel(g('SaturationAdjustment'),m.hs)).sum(-1);dL=(W*sel(g('LuminanceAdjustment'),m.hl)).sum(-1)
        if nohsl:dh=dh*0;ds=ds*0;dL=dL*0
        if 'cw' in m.opt:
            qc=(C/.3).clamp(0,1);dh=dh*(1+interp(m.cw[0],qc));ds=torch.where(ds>0,ds*(1+interp(m.cw[1],qc)),ds);dL=dL*(1+interp(m.cw[2],qc))
        h=h+dh*soft;C1=C*(1+ds).clamp(min=0)
        v=z('Vibrance');vh=(1+(W*m.warm).sum(-1)) if 'cw' in m.opt else 1.;C1=C1*(1+torch.where(v>=0,v*vh*interp(m.vib[0]+.8,C/.3),v*interp(m.vib[1]+.8,C/.3))).clamp(min=0)
        v=z('Saturation');C1=C1*(1+torch.where(v>=0,v*m.sat[0],v*m.sat[1])).clamp(min=0)*(1+ks).clamp(.2,3)
        Ln=l[...,0]*(1+dL*cw).clamp(min=.05)
        a=h*2*math.pi;return unlab(torch.stack([Ln,C1*torch.cos(a),C1*torch.sin(a)],-1))
    def curves(m,c,B):
        s=B['s'];x=torch.linspace(0,1,1025);z=lambda k:s[k]/100
        s1,s2,s3=[s[k]/100 for k in('ParametricShadowSplit','ParametricMidtoneSplit','ParametricHighlightSplit')]
        # warp the axis so the splits land on fixed places
        xs=x[None].expand(B['n'],-1);u=torch.where(xs<s1,xs/s1*.25,torch.where(xs<s2,.25+(xs-s1)/(s2-s1)*.25,torch.where(xs<s3,.5+(xs-s2)/(s3-s2)*.25,.75+(xs-s3)/(1-s3)*.25)))
        p=xs
        for i,k in enumerate(['ParametricShadows','ParametricDarks','ParametricLights','ParametricHighlights']):
            v=z(k);e=torch.where(v>=0,v*interp(m.par[i,0],u),v*interp(m.par[i,1],u));p=p+e*4*xs*(1-xs)*.25
        tab=interp(B['C'][:,0],p)
        if 'csrgb' in m.opt:c=c@P2S.T
        f=lambda q:dec(interp(tab,enc(q.clamp(0,1))))
        hi=c.max(-1).values.clamp(0,1);lo=c.min(-1).values.clamp(0,1);a,b=f(hi),f(lo);cc=c.clamp(0,1)
        hp=b[...,None]+(cc-lo[...,None])*((a-b)/(hi-lo).clamp(min=1e-5))[...,None]
        pc=torch.stack([f(cc[...,i]) for i in range(3)],-1);w=torch.sigmoid(m.cmix);o=w*hp+(1-w)*pc
        o=torch.stack([dec(interp(B['C'][:,i+1],enc(o[...,i].clamp(0,1)))) for i in range(3)],-1)
        return o@S2P.T if 'csrgb' in m.opt else o
    def split(m,c,s):
        z=lambda k:s[k]/100
        e=enc(c.clamp(0,1));L=(e@T([.2126,.7152,.0722]));bal=z('SplitToningBalance')
        def tint(h,sa):
            h=h/60;r=torch.cat([(torch.abs(h-3)-1).clamp(0,1),(2-torch.abs(h-2)).clamp(0,1),(2-torch.abs(h-4)).clamp(0,1)],1);r=r-(r@T([.2126,.7152,.0722]))[:,None];return (r*sa)[:,None,:]
        if 'split2' in m.opt:
            q=(L+bal*m.balk).clamp(0,1);a1=z('SplitToningShadowSaturation');a2=z('SplitToningHighlightSaturation');w1=interp(m.s2[0],q);w2=interp(m.s2[1],q)
            g=(e-L[...,None])
            o=e+tint(s['SplitToningShadowHue'],a1)*w1[...,None]+tint(s['SplitToningHighlightHue'],a2)*w2[...,None]+tint(s['ColorGradeMidtoneHue'],z('ColorGradeMidtoneSat'))*(m.samp[2]*4*L*(1-L))[...,None]
            o=o-g*(m.pull[0]*a1*w1+m.pull[1]*a2*w2)[...,None]
            return dec(o.clamp(0,1))
        q=(L+bal*.25).clamp(0,1);ws=interp(torch.sigmoid(m.sw*10),q);wt=interp(torch.sigmoid(m.tw*10),q);keep=4*L*(1-L)
        o=e+tint(s['SplitToningShadowHue'],z('SplitToningShadowSaturation'))*(ws*m.samp[0]*keep)[...,None]+tint(s['SplitToningHighlightHue'],z('SplitToningHighlightSaturation'))*(wt*m.samp[1]*keep)[...,None]+tint(s['ColorGradeMidtoneHue'],z('ColorGradeMidtoneSat'))*(m.samp[2]*keep)[...,None]
        return dec(o.clamp(0,1))
    def reg(m):
        r=(m.hq**2).mean()*.3+((m.dh-T([.8,.8,.7]))**2).mean()*.02
        # no slider, at any setting, may reverse a grey ramp
        S=m.syn;o=m(S);l=lab(o.clamp(0,1))[...,0];d=l[:,1:]-l[:,:-1];r=r+torch.relu(.0015-d).mean()*400*(.05/REG)
        if 'tie' in m.opt: r=r+((m.D[:,0]+m.D[:,1])**2).mean()*.6+(m.hh-m.hh.mean()).pow(2).mean()*6+(m.hs-m.hs.mean(0)).pow(2).mean()*.3+(m.hl-m.hl.mean(0)).pow(2).mean()*.6+((m.par[:,0]+m.par[:,1])**2).mean()*.3+((m.ch-m.ch.mean())**2).mean()*2+((m.cs-m.cs.mean())**2).mean()*1
        for t in(m.D,m.par,m.s2):r=r+((t[...,2:]-2*t[...,1:-1]+t[...,:-2])**2).mean()*3+(t**2).mean()*.02
        return r+((m.vh-1/12)**2).mean()*1+((m.vs-1)**2).mean()*.02+((m.vl-.6)**2).mean()*.02+(m.vw**2).mean()*.03+(m.ad**2).mean()*.02+(m.pull**2).mean()*.02+(m.warm**2).mean()*.05+(m.cw**2).mean()*.05+((m.ch-.35)**2).mean()*.3+((m.cs-.5)**2).mean()*.1+((m.cal**2).mean()+(m.calq**2).mean())*.02+((m.hh-.08)**2).mean()*1+((m.hs-1)**2).mean()*.02+((m.hl-.35)**2).mean()*.05+(m.vib**2).mean()*.02+(m.clS**2).mean()*.05+(m.ks**2).mean()*.05+(m.g**2).mean()*.02
REG=float(os.environ.get('REG','.05'));LRT=float(os.environ.get('LRT','.02'))
def loss(o,Y,w=None):
    d=(lab(o.clamp(0,1.0))-lab(Y))*T([1.,2.,2.]);d=(d**2).sum(-1)+1e-6;q=torch.sqrt(d);q=torch.where(q<.05,q*q/.1+.025-0.025,q-.025)
    return q.mean()
def synthetic(rng):
    n=48;x=np.linspace(.0,1,40);X=np.repeat((np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4))[None,:,None],n,0).repeat(3,2);V=np.zeros((n,len(KEYS)));ix=lambda k:KEYS.index(k)
    V[:,ix('ParametricShadowSplit')]=25;V[:,ix('ParametricMidtoneSplit')]=50;V[:,ix('ParametricHighlightSplit')]=75
    T1=['Contrast2012','Highlights2012','Shadows2012','Whites2012','Blacks2012','Clarity2012','Dehaze','ParametricShadows','ParametricDarks','ParametricLights','ParametricHighlights']
    for i in range(22):V[i,ix(T1[i//2])]=100*(1-2*(i%2))
    for i in range(22,n):
        for k in T1[:5]:V[i,ix(k)]=rng.uniform(-100,100)
    Lx=np.cbrt(X[...,0]);q=np.linspace(0,1,1025)
    return stack([dict(X=X[i],Y=X[i],B=Lx[i],H=X[i,:,0],pp=np.float32(0),pc=np.percentile(Lx[i],[1,10,50,90,99]),v=V[i],c=[q]*4) for i in range(n)])
def train(E,opt=(),it=900,lr=.02,verbose=False,init=None):
    m=LR(opt)
    if init:m.load_state_dict(init)
    B=stack(E);rng=np.random.default_rng(1);m.syn=synthetic(rng);o=torch.optim.Adam(m.parameters(),lr=lr);sch=torch.optim.lr_scheduler.OneCycleLR(o,lr*1.5,total_steps=it,pct_start=.15)
    for i in range(it):
        if i%25==0:m.syn=synthetic(rng)
        o.zero_grad();l=loss(m(B),B['Y']);(l+m.reg()*REG).backward();nn.utils.clip_grad_norm_(m.parameters(),1.);o.step();sch.step()
        if verbose and i%150==0:print(i,round(l.item(),5),flush=True)
    return m
def score(m,E):
    B=stack(E)
    with torch.no_grad():o=m(B).cpu().numpy()
    return {e['name']:float(dE00(o[i],e['Y']).mean()) for i,e in enumerate(E)}
if __name__=='__main__':
    torch.set_num_threads(1);opt=tuple(sys.argv[1].split(','));fold=int(sys.argv[2]);it=int(sys.argv[3])
    E=dataset(500);t=time.time();base={e['name']:float(dE00(e['X'],e['Y']).mean()) for e in E}
    if fold<0: tr,te=E,E
    else:
        names=sorted({e['name'] for e in E},key=lambda n:hash(n)%1 or n);te=[e for i,e in enumerate(E) if i%4==fold];tr=[e for i,e in enumerate(E) if i%4!=fold]
    m=train(tr,opt,it,LRT);a,b=score(m,tr),score(m,te);v=lambda d:np.array(list(d.values()))
    print(sys.argv[1],REG,LRT,it,'fold',fold,'no-op %.2f'%v({k:base[k] for k in b}).mean(),'| train mean %.2f'%v(a).mean(),'| test mean %.2f median %.2f'%(v(b).mean(),np.median(v(b))),'| %.0fs'%(time.time()-t),'worst',sorted(((round(x,1),k[:18]) for k,x in b.items()),reverse=True)[:5],flush=True)
    torch.save(m.state_dict(),S+f"m_{sys.argv[1].replace(',','-')}_{fold}.pt")
