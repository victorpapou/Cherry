import numpy as np,math
from PIL import Image,ImageDraw
from scipy.ndimage import distance_transform_edt as edt,label
nz=lambda v:v/np.linalg.norm(v,axis=-1,keepdims=True)
D=nz(np.array([.26,.39,.88]));look,lean=math.radians(17),math.radians(30)
AX=np.array([-math.sin(lean)*math.cos(look),math.cos(lean)*math.cos(look),math.sin(look)])
TIPS=[(-.52,.66,1.05,-.10),(-.42,-.06,1.04,.08),(.90,.32,1.08,-.08),(.40,-.42,1.05,.08)]
R,PET,STEM,GAP,LINE=8.,1.8,2.2,1.0,1.5
def petal(x,y,rr,bend,c):
    tip=nz(np.array([x,y,math.sqrt(max(rr*rr-x*x-y*y,1e-4))]));s=np.linspace(0,1,40)[:,None]
    w=math.acos(np.clip(D@tip,-1,1));q=s*c
    d=(np.sin((1-q)*w)*D+np.sin(q*w)*tip)/math.sin(w)
    d=nz(d+nz(np.cross(D,tip))*bend*np.sin(np.pi*q));return d*(1+(rr-1)*q**2)
def stem(c):
    s=np.linspace(0,1,30)[:,None]*c
    return (1-s)**2*D+2*s*(1-s)*D*1.28+s*s*np.array([.60,.84,.95])
def rot(t):
    K=np.array([[0,-AX[2],AX[1]],[AX[2],0,-AX[0]],[-AX[1],AX[0],0]]);return np.eye(3)+math.sin(t)*K+(1-math.cos(t))*K@K
def soft(u):u=min(max(u,0),1);return u*u*(3-2*u)
def bare(kind,val,W,H,k,cx,cy,sx,sy):
    yy,xx=np.mgrid[:H,:W];x=(xx+.5-cx)/k/sx;y=-(yy+.5-cy)/k/sy;r=np.hypot(x,y)
    m=(r<R)&(r>R-LINE)
    if kind=='pie' and val>0:m|=(r<R-.1)&((np.arctan2(x,y)/(2*math.pi))%1<val)
    if kind=='watch':
        # two hands: the long one goes once round in an hour, the short one in a minute; `val` is hours
        for a,l in((val*2*math.pi,4.8),(val*120*math.pi,2.9)):
            t=np.clip(x*math.sin(a)+y*math.cos(a),0,l);m|=np.hypot(x-t*math.sin(a),y-t*math.cos(a))<LINE*.5
    return m,x,y,r
REACH=.86
def close(m,q):
    g=edt(~m)<=q;return edt(g)>q
def clean(m,least):
    a,_=label(m);c=np.bincount(a.ravel());keep=c>=least;keep[0]=False;return keep[a]
def sign(old,new,th,px,size,ss=4,dx=0,sx=1,sy=1):
    """th: None = the bare circle; 0 = the tail as on the logo; it hides at both ends of -pi..pi."""
    W,H=size[0]*ss,size[1]*ss;k=px*ss;cx,cy=W/2+dx*k,H/2
    b,x,y,r=bare(*new,W,H,k,cx,cy,sx,sy)
    if th is not None:
        a,*_=bare(*old,W,H,k,cx,cy,sx,sy);M=rot(th).T
        root=D@M
        # what the tail has passed over is already the new state
        across=x*math.cos(lean)+y*math.sin(lean);at=(root[0]*math.cos(lean)+root[1]*math.sin(lean))*R
        w=soft((abs(th)-math.radians(65))/math.radians(45))
        at=(1-w)*at+w*(R+2)*(1 if th>0 else -1)
        b=np.where(across<at,b,a)
        c=1-soft((abs(th)-math.radians(72))/math.radians(55))
        if c>.02:
            def draw(P,wd,flat=False):
                P=P@M;q=np.stack([cx+P[:,0]*R*k,cy-P[:,1]*R*k],1);out=[]
                for keep in (P[:,2]>0,P[:,2]<=0):
                    im=Image.new('1',(W,H));d=ImageDraw.Draw(im);h=wd*k/2
                    for i in range(len(q)-1):
                        if keep[i]:
                            v=q[i+1]-q[i];n=np.hypot(*v);
                            if n<1e-6:continue
                            v=np.array([-v[1],v[0]])/n*h;d.polygon([tuple(p) for p in(q[i]+v,q[i+1]+v,q[i+1]-v,q[i]-v)],fill=1)
                    for i in range(len(q)-(1 if flat else 0)):
                        if keep[i] and not(flat and np.hypot(*(q[i]-q[-1]))<h):d.ellipse((q[i][0]-h,q[i][1]-h,q[i][0]+h,q[i][1]+h),fill=1)
                    out.append(np.array(im))
                return out
            parts=[draw(petal(*t,c*REACH),PET*(.6+.4*c)) for t in TIPS]+[draw(stem(c),STEM*(.6+.4*c))]
            f=np.any([p[0] for p in parts],0);bk=np.any([p[1] for p in parts],0)
            whole=close(f|bk,.7*k)
            near=edt(~f)<=edt(~bk) if bk.any() and f.any() else np.full(f.shape,f.any())
            f=whole&near;bk=whole&~near&(r>R+GAP)
            t=clean(f|bk,3.2*k*k);f&=t
            if f.any():b=clean(b&(edt(~f)>GAP*k),3.2*k*k)
            b=b|t
    return b.reshape(size[1],ss,size[0],ss).mean((1,3))
