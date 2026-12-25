import mlx.core as mx, mlx.nn as nn
def unshuffle(x,r=2): n,h,w,c=x.shape; return x.reshape(n,h//r,r,w//r,r,c).transpose(0,1,3,5,2,4).reshape(n,h//r,w//r,c*r*r)
def shuffle(x,r=2): n,h,w,c=x.shape; return x.reshape(n,h,w,c//(r*r),r,r).transpose(0,1,4,2,5,3).reshape(n,h*r,w*r,c//(r*r))
class Block(nn.Module):
    def __init__(s,c): super().__init__(); s.a=nn.Conv2d(c,c,3,padding=1); s.b=nn.Conv2d(c,c,3,padding=1); s.b.weight=s.b.weight*.2
    def __call__(s,x): return x+s.b(nn.relu(s.a(x)))
class Net(nn.Module):
    def __init__(s,w=64,blocks=(2,2,4,2,2)):
        super().__init__(); a,b,m,d,e=blocks; s.first=nn.Conv2d(12,w,3,padding=1)
        s.e1=[Block(w) for _ in range(a)]; s.d1=nn.Conv2d(w,2*w,2,stride=2); s.e2=[Block(2*w) for _ in range(b)]; s.d2=nn.Conv2d(2*w,4*w,2,stride=2); s.mid=[Block(4*w) for _ in range(m)]
        s.u2=nn.Conv2d(4*w,8*w,1); s.g2=[Block(2*w) for _ in range(d)]; s.u1=nn.Conv2d(2*w,4*w,1); s.g1=[Block(w) for _ in range(e)]; s.last=nn.Conv2d(w,12,3,padding=1); s.last.weight=s.last.weight*0.05
    def __call__(s,x):   # gives what has to be added to the picture
        y=s.first(unshuffle(x)); 
        for q in s.e1: y=q(y)
        k1=y; y=s.d1(y)
        for q in s.e2: y=q(y)
        k2=y; y=s.d2(y)
        for q in s.mid: y=q(y)
        y=shuffle(s.u2(y))+k2
        for q in s.g2: y=q(y)
        y=shuffle(s.u1(y))+k1
        for q in s.g1: y=q(y)
        return shuffle(s.last(y))
