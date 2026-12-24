import numpy as np,math,ctypes
from scipy.ndimage import distance_transform_edt as edt
from flat import nz,D,AX,rot,soft,bare,close
import flat
L=ctypes.CDLL('./r.dylib');fp=ctypes.POINTER(ctypes.c_float)
R=8.;GAP=1.0;lean=math.radians(30)
# tips as on the logo: screen x, y, distance from the centre, side bend
TIPS=[(-.52,.74,1.16,-.13),(-.52,-.06,1.14,.10),(1.04,.56,1.26,-.13),(.60,-.52,1.16,.10)]
def grid(P):
    a,b,c,d=P[:-1,:-1],P[1:,:-1],P[:-1,1:],P[1:,1:]
    return np.concatenate([np.stack([a,b,c],2).reshape(-1,3,3),np.stack([b,d,c],2).reshape(-1,3,3)])
def petal(x,y,rr,bend,round_):
    tip=nz(np.array([x,y,math.sqrt(max(rr*rr-x*x-y*y,1e-4))]))
    s=(1-np.cos(np.linspace(0,1,48)*np.pi))[:,None]/2;w=math.acos(np.clip(D@tip,-1,1))
    d=(np.sin((1-s)*w)*D+np.sin(s*w)*tip)/math.sin(w)
    d=nz(d+nz(np.cross(D,tip))*bend*np.sin(np.pi*s));C=d*(1+.04*np.sin(np.pi*s)+(rr-1)*s**2.6)
    T=nz(np.gradient(C,axis=0));B=nz(np.cross(d,T));U=np.cross(T,B)
    if round_:hw=(.105+.075*np.sin(np.pi*np.minimum(s*1.05,1))**1)*np.sqrt(np.clip(1-np.clip((s-.86)/.14,0,1)**2,0,1))
    else:hw=.10*(1-s)**.6+.105*np.sin(np.pi*s**.8)*(1-s*.35)
    a=np.linspace(0,2*np.pi,17)[None,:,None]
    return grid(C[:,None]+B[:,None]*hw[:,None]*np.cos(a)+U[:,None]*hw[:,None]*.45*np.sin(a))
def stem(low):
    s=np.linspace(low,1,30)[:,None];C=(1-s)**2*D*1.02+2*s*(1-s)*D*1.30+s*s*np.array([.70,.98,.98])
    T=nz(np.gradient(C,axis=0));X=nz(np.cross(T,[0.,0,1]));Y=np.cross(T,X);a=np.linspace(0,2*np.pi,25)[None,:,None]
    r=.135+.03*s**2
    P=C[:,None]+(X[:,None]*np.cos(a)+Y[:,None]*np.sin(a))*r[:,None]
    return np.concatenate([grid(P),grid(np.stack([np.broadcast_to(C[-1],P[-1].shape),P[-1]])),grid(np.stack([np.broadcast_to(C[0],P[0].shape),P[0]]))])
MESH={k:(np.concatenate([petal(*t,k) for t in TIPS]),stem(0),stem(.42)) for k in(0,1)}
def zbuf(V,M,g,W,H,k,cx,cy):
    v=V@M*g;q=np.ascontiguousarray(np.stack([cx+v[...,0]*R*k,cy-v[...,1]*R*k,v[...,2]],-1).astype('f4'))
    z=np.full((H,W),-9,'f4');s=np.zeros_like(z);c=np.zeros(q.shape[:2],'f4')
    L.raster(len(q),q.ctypes.data_as(fp),c.ctypes.data_as(fp),W,H,z.ctypes.data_as(fp),s.ctypes.data_as(fp));return z
def cut(z,gap,k):
    """Room round the shape: full in front, none where it dips behind the rim."""
    f=z>-8
    if not f.any():return f
    d,(i,j)=edt(~f,return_indices=True);t=np.clip(z[i,j]/.45,0,1)
    return (d<=gap*k*t*t*(3-2*t))&(z[i,j]>0)
def sign(old,new,th,px,size,ss=4,dx=0,sx=1,sy=1,kind=0):
    W,H=size[0]*ss,size[1]*ss;k=px*ss;cx,cy=W/2+dx*k,H/2
    b,x,y,r=bare(*new,W,H,k,cx,cy,sx,sy)
    if th is not None:
        a,*_=bare(*old,W,H,k,cx,cy,sx,sy);M=rot(th).T;root=D@M
        across=x*math.cos(lean)+y*math.sin(lean);at=(root[0]*math.cos(lean)+root[1]*math.sin(lean))*R
        w=soft((abs(th)-math.radians(50))/math.radians(50));at=(1-w)*at+w*(R+1)*(1 if th>0 else -1)
        b=np.where(across<at,b,a)
        # going away it keeps its shape and only recedes, till the circle covers it whole
        g=1-.5*soft((abs(th)-math.radians(84))/math.radians(80))
        leaf,st,top=[zbuf(m,M,g,W,H,k,cx,cy) for m in MESH[kind]]
        if kind:
            m=close(leaf>-8,.55*k);_,(i,j)=edt(~(leaf>-8),return_indices=True);leaf=np.where(m,leaf[i,j],-9)
        leaf=np.where(cut(top,.7,k)&~(st>-8),-9,leaf)
        z=np.maximum(leaf,st);z=np.where(st>-8,st,z)
        seen=z>np.sqrt(np.clip(1-(r/R)**2,0,1))-.03
        room=cut(np.where(seen|(r>R),z,-9),GAP*(1-soft((abs(th)-math.radians(68))/math.radians(28))),k)
        b=flat.clean(b&~room,1.4*k*k)|((z>-8)&((z>np.sqrt(np.clip(1-(r/R)**2,0,1))-.03)|(r>R-.2)))
    return b.reshape(size[1],ss,size[0],ss).mean((1,3))
