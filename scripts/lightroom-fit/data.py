import sys; sys.path.insert(0,'.')
from load import *
from multiprocessing import Pool
from scipy.ndimage import gaussian_filter
import pickle
def srgb_dec(x): return np.where(x<=0.04045,x/12.92,((x+0.055)/1.055)**2.4)
def area(a,h,w):
    # linear-light box resize via PIL per channel
    return np.stack([np.asarray(Image.fromarray(a[...,c].astype(np.float32),'F').resize((w,h),Image.BOX)) for c in range(3)],-1)
def job(p):
    raw,prev,i,v,x=load(p)
    X=raw.astype(np.float64)/65535
    CM=np.array(i['CM']).reshape(3,3);SX=np.array([[0.4360747,0.3850649,0.1430804],[0.2225045,0.7168786,0.0606169],[0.0139322,0.0971045,0.7141733]])
    K=np.linalg.inv(SX)@np.linalg.inv(CM);K=np.eye(3) if np.abs(K-np.eye(3)).max()<.004 else K
    X=X@K.T
    if v.get('HasCrop')=='True':
        H,W=X.shape[:2]; t,l,b,r=[float(v.get('Crop'+k,d)) for k,d in (('Top',0),('Left',0),('Bottom',1),('Right',1))]
        X=X[int(round(t*H)):int(round(b*H)),int(round(l*W)):int(round(r*W))]
    Y=srgb_dec(prev/255.0)
    h0,w0=prev.shape[:2]; k=min(1,512/max(h0,w0)); h,w=int(round(h0*k)),int(round(w0*k))
    look=re.search(r'<crs:Look(.*?)</crs:Look>',x,re.S)
    return dict(K=K,name=os.path.basename(p)[:-4],path=p,X=area(X,h,w).astype(np.float32),Y=area(Y,h,w).astype(np.float32),v=v,look=look.group(1) if look else '',ar=(X.shape[1]/X.shape[0],w0/h0),mask=('MaskGroup' in x or 'GradientBased' in x or 'PaintBased' in x))
if __name__=='__main__':
    ps=sorted(glob.glob(os.environ['PRESETS']+'/**/*.dng',recursive=True))
    with Pool(8) as q: D=q.map(job,ps)
    seen=set();E=[]
    for d in D:
        k=d['name']+str(d['X'].shape)
        if k in seen: continue
        seen.add(k);E.append(d)
    pickle.dump(E,open(S+'/data.pkl','wb'))
    from collections import Counter
    print(Counter(tuple(np.round(d['K'][0],3)) for d in E));print([d['name'] for d in E if d['K'][0,0]!=1])
    print(len(E),[ (d['name'],d['ar']) for d in E if abs(d['ar'][0]/d['ar'][1]-1)>0.01],'masks',[d['name'] for d in E if d['mask']])
    enc=lambda x:np.where(x<=0.0031308,12.92*x,1.055*np.clip(x,0,None)**(1/2.4)-0.055)
    cells=[]
    for d in E:
        im=np.concatenate([d['X'],d['Y']],1); im=(np.clip(enc(im),0,1)*255).astype(np.uint8); m=Image.fromarray(im); m.thumbnail((300,170)); c=Image.new('RGB',(304,172)); c.paste(m,(2,1)); cells.append(c)
    n=6; sh=Image.new('RGB',(304*n,172*((len(cells)+n-1)//n)))
    for q,c in enumerate(cells): sh.paste(c,(304*(q%n),172*(q//n)))
    sh.save(S+'/pairs.jpg',quality=88)
