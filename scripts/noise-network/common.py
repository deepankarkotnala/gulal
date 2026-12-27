import subprocess,struct,os,numpy as np,json
S=os.environ['PHOTERY_NOISE']+'/'
class Reader:
    def __init__(s): s.p=subprocess.Popen([S+'dec'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    def __call__(s,path):
        s.p.stdin.write((path+'\n').encode()); s.p.stdin.flush(); w,h=struct.unpack('<ii',s.p.stdout.read(8))
        return np.frombuffer(s.p.stdout.read(w*h*3),np.uint8).reshape(h,w,3) if w else None
