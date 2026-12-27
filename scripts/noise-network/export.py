import sys, os, numpy as np, coremltools as ct, warnings, logging, time
warnings.filterwarnings('ignore'); logging.disable(logging.CRITICAL); S=os.environ['PHOTERY_NOISE']+'/'; sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
from coremltools.converters.mil import Builder as mb; from coremltools.converters.mil.mil import types
import mlx.core as mx; from net import Net; from mlx.utils import tree_unflatten
name,out,T=sys.argv[1],sys.argv[2],512; W=dict(mx.load(S+name)); w=W['first.weight'].shape[0]; A={k:np.array(v).astype(np.float32) for k,v in W.items()}
def conv(x,n,stride=1): k=A[n+'.weight'].transpose(0,3,1,2); return mb.conv(x=x,weight=k.astype(np.float16),bias=A[n+'.bias'].astype(np.float16),strides=[stride,stride],pad_type='valid' if stride==k.shape[2] else 'same')
def block(x,n): return mb.add(x=x,y=conv(mb.relu(x=conv(x,n+'.a')),n+'.b'))
count=lambda s: len({k.split('.')[1] for k in A if k.startswith(s+'.')})
@mb.program(input_specs=[mb.TensorSpec(shape=(1,3,T,T),dtype=types.fp16)],opset_version=ct.target.macOS14)
def prog(x):
    y=conv(mb.pixel_unshuffle(x=x,downscale_factor=np.uint32(2)),'first')
    for i in range(count('e1')): y=block(y,f'e1.{i}')
    k1=y; y=conv(y,'d1',2)
    for i in range(count('e2')): y=block(y,f'e2.{i}')
    k2=y; y=conv(y,'d2',2)
    for i in range(count('mid')): y=block(y,f'mid.{i}')
    y=mb.add(x=mb.pixel_shuffle(x=conv(y,'u2'),upscale_factor=2),y=k2)
    for i in range(count('g2')): y=block(y,f'g2.{i}')
    y=mb.add(x=mb.pixel_shuffle(x=conv(y,'u1'),upscale_factor=2),y=k1)
    for i in range(count('g1')): y=block(y,f'g1.{i}')
    return mb.pixel_shuffle(x=conv(y,'last'),upscale_factor=2,name='y')
m=ct.convert(prog,minimum_deployment_target=ct.target.macOS14,compute_precision=ct.precision.FLOAT16,compute_units=ct.ComputeUnit.CPU_AND_NE)
m.short_description='Noise removal for Photery. Input: display values 0...1, output: what has to be added.'; m.author='Trained on this Mac'; m.save(out)
# the same picture through both
net=Net(w,(count('e1'),count('e2'),count('mid'),count('g2'),count('g1'))); net.update(tree_unflatten(list(W.items()))); g=np.random.default_rng(1)
yy,xx=np.mgrid[0:T,0:T]/T; x=np.clip(np.stack([.5+.4*np.sin(9*xx),.3+.3*yy,.6-.4*xx*yy],0)[None]+g.normal(size=(1,3,T,T))*.05,0,1).astype(np.float16)
a=np.array(net(mx.array(x.transpose(0,2,3,1).astype(np.float32)))).transpose(0,3,1,2); q=ct.models.MLModel(out,compute_units=ct.ComputeUnit.CPU_AND_NE); b=q.predict({'x':x})['y']; t=time.perf_counter(); [q.predict({'x':x}) for _ in range(10)]
print(f'{name}: width {w}, {sum(v.size for v in A.values())/1e6:.1f} M weights, largest difference {np.abs(a-b).max():.5f}, typical noise taken away {np.abs(a).mean():.4f}, {(time.perf_counter()-t)*100:.1f} ms per tile')
