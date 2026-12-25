import sys,struct,os,re,collections
# Walk TIFF/DNG IFDs: list sub-images, and pull out the XMP packet.
TYPES={1:1,2:1,3:2,4:4,5:8,6:1,7:1,8:2,9:4,10:8,11:4,12:8,13:4}
def ifds(b):
    e='<' if b[:2]==b'II' else '>'
    out=[];todo=[(struct.unpack(e+'I',b[4:8])[0],'0')]
    while todo:
        off,name=todo.pop(0)
        if off==0 or off+2>len(b) or len(out)>40: continue
        n=struct.unpack(e+'H',b[off:off+2])[0];tags={}
        for k in range(n):
            p=off+2+12*k;t,ty,c=struct.unpack(e+'HHI',b[p:p+8]);sz=TYPES.get(ty,1)*c
            q=p+8 if sz<=4 else struct.unpack(e+'I',b[p+8:p+12])[0]
            tags[t]=(ty,c,b[q:q+sz])
        def ints(t,tags=tags,e=e):
            if t not in tags: return None
            ty,c,d=tags[t]; f={3:'H',4:'I',13:'I',1:'B'}.get(ty)
            return list(struct.unpack(e+f*c,d)) if f else None
        out.append((name,tags,ints))
        for i,s in enumerate(ints(330) or []): todo.append((s,name+'.'+str(i)))
        nx=struct.unpack(e+'I',b[off+2+12*n:off+6+12*n])[0]
        if nx: todo.append((nx,name+'n'))
    return out
if __name__=='__main__':
    for p in sys.argv[1:]:
        b=open(p,'rb').read(); L=ifds(b); r=[]
        for name,tags,ints in L:
            one=lambda t:(ints(t) or [None])[0]
            if one(256): r.append(f"[{name}] sub={one(254)} {one(256)}x{one(257)} comp={one(259)} photo={one(262)} spp={one(277)} bits={one(258)}")
        t0=L[0][1]; mdl=t0.get(272,(0,0,b''))[2].rstrip(b'\0').decode('latin1'); x=t0.get(700)
        print(os.path.basename(p),'|',mdl,'| xmp',len(x[2]) if x else 0,'|',' ; '.join(r))
