import numpy as np,math
from PIL import Image,ImageDraw
from flat import nz,D,rot,soft,bare,clean
from star import grid,edt,L,fp
from flat import close,label,AX
from scipy.ndimage import affine_transform,gaussian_filter,map_coordinates,uniform_filter
LINE=1.5;CUT=.8;SLIM=.85;R=8.;GAP=1.;lean=math.radians(30)
E1=nz(np.array([1.,0,0])-D[0]*D);E2=np.cross(D,E1)
STALK=math.radians(53)
def petal(a,reach=math.radians(56),lift=.07,bend=0.,near=None):
    """One of five equal leaves: `a` is where it points round the stalk."""
    s=(1-np.cos(np.linspace(0,1,48)*np.pi))[:,None]/2
    # off the ball and up: the tip bends away from the tomato, as a cherry's does
    t=a+bend*(2*s-1);far=.84*s;up=1.01-.075*np.sin(np.pi*s)+.10*s**3
    side=np.cos(t)*E1+np.sin(t)*E2;C=D*up+side*far;d=nz(D-side*(.5*s))
    T=nz(np.gradient(C,axis=0));B=nz(np.cross(d,T));U=np.cross(T,B)
    # to a hard point: the sides run straight in over the last part
    hw=.105*(1-s)**.7*(1-s**3)+.125*np.sin(np.pi*s**.75)*(1-s*.25)
    q=np.linspace(0,2*np.pi,17)[None,:,None];c=np.cos(q);one=np.ones_like(c)*np.ones_like(s)[:,None]
    if near is not None:
        # a leaf beside the stalk is drawn slimmer on that side, so the two part cleanly
        to=math.cos(near)*E1+math.sin(near)*E2;sd=np.sign((B*to).sum(-1))[:,None,None]
        one=np.where(c*sd>0,1-SLIM*(lambda u:u*u*(3-2*u))(np.clip(s/.35,0,1))[:,None],1.)
    return grid(C[:,None]+B[:,None]*hw[:,None]*c*one+U[:,None]*hw[:,None]*.45*np.sin(q))
def stalk():
    s=np.linspace(0,1,30)[:,None];out=math.cos(STALK)*E1+math.sin(STALK)*E2
    C=(1-s)**2*D*.98+2*s*(1-s)*D*1.36+s*s*(D*1.42+out*.62)
    T=nz(np.gradient(C,axis=0));X=nz(np.cross(T,[0.,0,1]));Y=np.cross(T,X);a=np.linspace(0,2*np.pi,25)[None,:,None]
    P=C[:,None]+(X[:,None]*np.cos(a)+Y[:,None]*np.sin(a))*(.13+.03*s**2)[:,None]
    return np.concatenate([grid(P),grid(np.stack([np.broadcast_to(C[-1],P[-1].shape),P[-1]]))])
SMALL=.84
fit=lambda P:D+(P-D)*SMALL
LEAF=fit(np.concatenate([petal(STALK+math.radians(36+72*i),near=STALK if i in(0,4) else None) for i in range(5)]));STEM=stalk();n_=len(STEM)
_s=np.linspace(0,1,30)
def _attr():
    # how far along the stalk each corner sits, in the order grid() lays them
    a=np.repeat(_s[:,None],25,1);A,B,C_,E=a[:-1,:-1],a[1:,:-1],a[:-1,1:],a[1:,1:]
    v=np.concatenate([np.stack([A,B,C_],2).reshape(-1,3),np.stack([B,E,C_],2).reshape(-1,3)]);return np.concatenate([v,np.ones((n_-len(v),3))])
ALONG=_attr();END=fit(D*1.42+(math.cos(STALK)*E1+math.sin(STALK)*E2)*.62);STEM=fit(STEM)
def zbuf(V,M,g,W,H,k,cx,cy,attr=None):
    v=V@M*g;q=np.ascontiguousarray(np.stack([cx+v[...,0]*R*k,cy-v[...,1]*R*k,v[...,2]],-1).astype('f4'))
    z=np.full((H,W),-9,'f4');s=np.zeros_like(z);c=np.ascontiguousarray((np.zeros(q.shape[:2]) if attr is None else attr).astype('f4'))
    L.raster(len(q),q.ctypes.data_as(fp),c.ctypes.data_as(fp),W,H,z.ctypes.data_as(fp),s.ctypes.data_as(fp));return z,s
def disc(spec,r,x,y,args):
    """The circle under way: `fill` runs the old state to a whole disc, `open` lets the new one out of it."""
    how,st,u=spec
    if how=='fill':
        if st[0]=='pie':return bare('pie',st[1]+(1.001-st[1])*u,*args)[0]
        return bare(*st,*args)[0]|((r<R)&(r>(R-LINE)*(1-u)))
    return (r<R)&(r>(R-LINE)*u)|((r<(R-LINE)*u)&bare(*st,*args)[0])
def holes(m,least):
    return ~clean(~m,least)
def opened(m,q):
    if not m.any() or m.all():return m
    e=edt(m)>q
    return edt(~e)<=q if e.any() else e
_S=lambda u:(lambda c:c*c*(3-2*c))(np.clip(u,0,1))
def folded(P,c):
    """The leaves drawn in towards the stalk, `c` of their reach left."""
    h=(P@D)[...,None]*D;return h+(P-h)*c
def tail(th,W,H,k,cx,cy,x,y,r):
    """By the rim the shape is blended with its neighbours on the way, so no part of it can come or go at once."""
    if th>0:
        # leaving, the leaves melt into one hat, and from there on it is only the hat that moves
        q=soft((math.degrees(th)-26)/34)
        if q==0:return shape(th,W,H,k,cx,cy,x,y,r)
        f=hat(th,k,x,y)
        if q<1:return melt(shape(th,W,H,k,cx,cy,x,y,r),f,q,th,k)
        if 0:t=shape(th,W,H,k,cx,cy,x,y,r);g=np.where(t,edt(t),-edt(~t))/k;f=np.maximum(f-1.7*(1-q)**2.2,g-1.7*q**2.2)
        t=(f>0)&(up_ok(th,x,y))
        if not t.any():return t
        n,m=label(t)
        if m>1:a=np.bincount(n.ravel());a[0]=0;t=n==a.argmax()
        return t
    w=3.2*float(soft((math.degrees(abs(th))-62)/8))
    if w<.05:return shape(th,W,H,k,cx,cy,x,y,r)
    f=0;any_=False
    for o,q in((-.9,.2),(-.3,.3),(.3,.3),(.9,.2)):
        t=shape(th+math.radians(o*w),W,H,k,cx,cy,x,y,r);far=1.2*k
        if t.any():any_=True;f=f+q*np.clip(np.where(t,edt(t),-edt(~t)),-far,far)
        else:f=f-q*far
    t=f>0 if any_ else np.zeros((H,W),bool)
    if not t.any():return t
    n,m=label(t)
    if m>1:a=np.bincount(n.ravel());a[0]=0;t=n==a.argmax()
    return t
DROOP=.075;HAT=math.radians(60);AWAY=math.radians(80);PX_=48;HALF=9.
def bez(*p,n=40):
    t=np.linspace(0,1,n)[:,None];p=[np.array(q,float) for q in p]
    return (1-t)**3*p[0]+3*t*(1-t)**2*p[1]+3*t*t*(1-t)*p[2]+t**3*p[3]
def _drawn():
    """The hat, one clean outline: sideways and outwards (pt) of the place it sits on. Two sharp ends and the stalk."""
    L_,R_=(4.95,1.25),(-5.6,.85)
    P=np.concatenate([bez(L_,(3.2,-1.25),(1.6,-1.75),(-.2,-1.7)),bez((-.2,-1.7),(-2.2,-1.65),(-3.6,-.4),R_),
        bez(R_,(-3.7,.55),(-2.0,.5),(-1.15,1.3)),bez((-1.15,1.3),(-.95,1.95),(-.6,2.7),(.05,3.6)),
        bez((.05,3.6),(.6,4.6),(2.5,3.95),(2.0,2.75),n=24),bez((2.0,2.75),(1.5,1.9),(.95,1.3),(1.35,.75)),bez((1.35,.75),(2.0,-.05),(3.6,.25),L_)])
    n=int(2*HALF*PX_);im=Image.new('1',(n,n));ImageDraw.Draw(im).polygon([((a+HALF)*PX_,(HALF-b)*PX_) for a,b in P],fill=1);m=np.array(im)
    return gaussian_filter(np.where(m,edt(m),-edt(~m))/PX_,1.5).astype('f4')
DRAWN=_drawn()
_low=np.concatenate([bez((4.95,1.25),(3.2,-1.25),(1.6,-1.75),(-.2,-1.7)),bez((-.2,-1.7),(-2.2,-1.65),(-3.6,-.4),(-5.6,.85))])
_low=_low[np.argsort(_low[:,0])]
Q0=float(np.hypot(*(D@rot(HAT).T)[:2])*R)
def outline(f):
    """The outline of a field's inside, as (row,col) points, closed, always the same way round: a walk along pixel edges."""
    a=f>0;n_,q=label(a)
    if q>1:v=np.bincount(n_.ravel());v[0]=0;a=n_==v.argmax()
    a=np.pad(a,1).tolist();H=len(a);i=next(r for r in range(H) if any(a[r]));j=a[i].index(True)
    # corner (r,c) is the upper left of pixel (r,c); walk with the inside on the right
    r,c,d=i,j,0;st=(r,c);out=[];D4=((0,1),(1,0),(0,-1),(-1,0))
    L=((-1,0),(0,0),(0,-1),(-1,-1));Rr=((0,0),(0,-1),(-1,-1),(-1,0))
    while True:
        out.append((r,c));r+=D4[d][0];c+=D4[d][1]
        if (r,c)==st:break
        if a[r+L[d][0]][c+L[d][1]]:d=(d-1)%4
        elif not a[r+Rr[d][0]][c+Rr[d][1]]:d=(d+1)%4
    p=np.array(out,float)-1.5
    return (np.roll(p,1,0)+p*2+np.roll(p,-1,0))/4
def marks(p,th,k,H,W):
    """Both ends of the brim, the stalk's end, the two corners at its foot and the bottom: the same six places on either outline."""
    b=(D@rot(th).T)[:2];b=b/np.hypot(*b);m=np.array([-b[1],b[0]])
    X=(p[:,1]-(W/2-.5))/k;Y=((H/2-.5)-p[:,0])/k;up=X*b[0]+Y*b[1]-Q0;side=X*m[0]+Y*m[1]
    l=int(np.argmax(side+.25*up));r=int(np.argmax(-side+.12*up));s=int(np.argmax(up-.15*abs(side)))
    n=len(p);walk=lambda i,j:(i+np.arange((j-i)%n+1))%n
    way=[l,s,r] if (s-l)%n<(r-l)%n else [r,s,l]
    a,z=walk(way[0],s),walk(s,way[2]);foot=lambda w:int(w[np.argmin(np.hypot(up[w]-.4,side[w]))])
    low=walk(way[2],way[0]);bot=int(low[np.argmin(up[low])])
    return [way[0],foot(a),s,foot(z),way[2],bot]
def melt(t,f,q,th,k):
    """The tail's outline turning into the hat's, place by place, so its ends stay sharp and nothing is swapped."""
    H,W=t.shape;g=t.astype('f4')-.5;out=[]
    for p in(outline(g),outline(f)):
        i=marks(p,th,k,H,W);n=len(p);seg=[]
        for a,b in zip(i,i[1:]+i[:1]):
            w=(a+np.arange((b-a)%n+1))%n;c=p[w];d=np.r_[0,np.cumsum(np.hypot(*np.diff(c,axis=0).T))];u=np.linspace(0,d[-1],160,endpoint=False)
            seg.append(np.stack([np.interp(u,d,c[:,0]),np.interp(u,d,c[:,1])],1))
        out.append(np.concatenate(seg))
    p=out[0]*(1-q)+out[1]*q
    im=Image.new('1',(W,H));ImageDraw.Draw(im).polygon([(b,a) for a,b in p],fill=1);return np.array(im)
def up_ok(th,x,y):
    b=(D@rot(th).T)[:2];return x*b[0]+y*b[1]>0
def hat(th,k,x,y):
    """Signed distance (pt) to the hat at `th`. Its lower edge is always one curve: it unbends into the circle's rim,
    the whole hat bends with it and sinks below it, so the brim shortens from its ends and the stalk goes last."""
    u=min(max(th-HAT,0)/AWAY,1);b=(D@rot(th).T)[:2]*R;n=b/np.hypot(*b);m=np.array([-n[1],n[0]]);slim=1-.22*soft(u/.7)
    up=x*n[0]+y*n[1];side=x*m[0]+y*m[1];s0=side/slim;E=R+GAP;w=soft(u/.5)
    own=np.interp(s0,_low[:,0],_low[:,1]);rim=np.sqrt(np.clip(E*E-side**2,0,None))
    low=(Q0+own)*(1-w)+rim*w
    mid=(Q0-1.7)*(1-w)+E*w;top=Q0+4.2-(Q0+4.2-E)*u**1.2       # where the middle of the edge and the stalk's end are
    v=up-low;sink=5.9-(top-mid)
    f=map_coordinates(DRAWN,[(HALF-(v+own+sink))*PX_-.5,(s0+HALF)*PX_-.5],order=1,cval=-9.)
    return np.minimum(f,v) if u>0 else f
def shape(th,W,H,k,cx,cy,x,y,r):
    M=rot(th).T;g0=math.degrees(abs(th))
    # at the edge it gathers into one bud, so it sinks behind the circle whole
    c=1-.62*soft((g0-66)/36);g=1-.5*soft((g0-90)/38)
    P=folded(LEAF,c);few=0
    if th>0:
        # leaving, it loses its small leaves: two long ones and the stalk are left, one hat
        P=P.copy();n=len(P)//5;few=0.
        for q,to in((1,.12),(4,.12),(2,.55)):P[q*n:(q+1)*n]=folded(P[q*n:(q+1)*n],1-(1-to)*few)
    leaf,_=zbuf(P,M,g,W,H,k,cx,cy);st,al=zbuf(STEM,M,g,W,H,k,cx,cy,ALONG)
    # sharp between the leaves; only the bud at the edge is held together
    soft_in=0 if th>0 else .72*soft((g0-60)/16);shut=lambda m:close(m,soft_in*k) if soft_in*k>.5 else m
    on=st>-8;raw=on|(leaf>-8)
    if not raw.any():return raw
    _,(i,j)=edt(~raw,return_indices=True);z=np.where(on,st,leaf)[i,j]
    body=shut(raw)
    # the stalk's line is a straight wedge: nothing at the foot, `CUT` wide at the end and on past it, so what is left of
    # a leaf beside the stalk has one clean edge and never closes round the stalk's end
    grow=1-soft((g0-20)/40);e=END@M*R*g;ux,uy=x-e[0],y-e[1]
    ax=((math.cos(STALK)*E1+math.sin(STALK)*E2)@M)[:2];ax=ax/max(np.hypot(*ax),1e-3)
    along=ux*ax[0]+uy*ax[1];across=np.abs(-ux*ax[1]+uy*ax[0])
    d,(i,j)=edt(~on,return_indices=True);d=d/k
    past=np.where(along>0,across-1.12*g,99.)
    w=CUT*grow*uniform_filter(np.clip((al[i,j]-.22)/.6,0,1).astype('f4'),max(int(.7*k),1))
    line=~on&body&((d<w)|(past<CUT*grow-2.4*(1-grow)))
    ball=np.sqrt(np.clip(1-(r/R)**2,0,1));inner=R*.3+(R*.7+GAP)*min(max((g0-76)/27,0),1)
    # occlusion first, then rounded inner corners, and only then the stalk's line
    late=1-.85*soft((g0-93)/7)
    clear=(r>inner)|(g0<76)
    t=body&((z>ball-.14)|(r>R-.05))&clear
    if not t.any():return t
    t=shut(holes(t,1.*k*k))&clear&~line
    blunt=.46*float(soft((g0-70)/20))*late
    if blunt*k>.5:t=opened(t,blunt*k)
    # crumbs go, points stay: whatever hangs on a solid part is kept to its very tip
    core=opened(t,.22*late*k)
    if core.any():
        n,m=label(t&(edt(~core)<2.6*k));hit=np.zeros(m+1,bool);hit[np.unique(n[core])]=True;hit[0]=False;t=hit[n]
    if not t.any():return t
    n,m=label(t)
    if m>1:
        # one shape: what the rim leaves apart from it belongs behind the circle
        a=np.bincount(n.ravel());a[0]=0;t=n==a.argmax() if g0>60 else a[n]>=.7*k*k
    return t
THICK=5.;SEAM=0.
def tipped(st,nod,x,y):
    """The circle is the end of a puck tipped towards the menu by `nod`: the end is a true ellipse with an even rim,
    and the puck's side shows above it. The hands lie on the end but are drawn as thick as ever."""
    b=R*math.cos(nod);h=THICK*math.sin(nod);c=-h/2;I=R-LINE;B=b-LINE;v=y-c;up=np.clip(v,min(h,0),max(h,0))
    body=np.hypot(x,(v-up)*R/b)<R;hole=np.hypot(x/I,v/B)<1
    if st[0]=='pie' and st[1]>0:hole&=~((np.arctan2(x,v*I/B)/(2*math.pi))%1<st[1])
    if st[0]=='watch':
        for a,l in((st[1]*2*math.pi,4.8),(st[1]*120*math.pi,2.9)):
            e=np.array([l*math.sin(a),l*math.cos(a)*B/I]);n=float(np.hypot(*e));e=e/n
            t=np.clip(x*e[0]+v*e[1],0,n);hole&=np.hypot(x-t*e[0],v-t*e[1])>=LINE*.5
    if SEAM and h>0:
        q=np.hypot(x/R,v/b);g=SEAM*soft(h/2.2);hole|=(q>=1)&(np.hypot(x,(v-g)*R/b)<R)&(v>0)
    return body&~hole
def dwindle(b,k):
    """A bit of the circle cut off between leaves closes up quickly as it gets small, so it is never a speck."""
    n,m=label(b)
    if not m:return b
    a=np.bincount(n.ravel())/k/k;a[0]=0;e=.75*(1-_S((a-1.2)/3.2));e[0]=0;e[a>20]=0
    if not e.any():return b
    d=edt(b);core=d>e[n]*k;out=b&(e[n]==0)
    for i in np.flatnonzero(e):
        q=core&(n==i)
        if q.any():out|=opened(q,.12*k)
    return clean(out,.4*k*k)
def sign(spec,th,px,size,ss=4,move=(0,0),warp=(),turn=0,nod=0):
    """`move`: pt right and up. `warp`: (angle, e) pairs, longer by `e` along the angle and narrower across."""
    W,H=size[0]*ss,size[1]*ss;k=px*ss;cx,cy=W/2,H/2;args=(W,H,k,cx,cy,1,1)
    _,x,y,r=bare('ring',0,*args);b=disc(spec,r,x,y,args)
    if nod:b=tipped(spec[1],nod,x,y)
    if turn:
        # the state itself carried round, counterclockwise
        c,q=math.cos(turn),math.sin(turn);I=np.array([[c,q],[-q,c]]);C=np.array([H/2-.5,W/2-.5]);b=affine_transform(b.astype('f4'),I,C-I@C,order=1)>.5
    if th is not None:
        t=tail(th,W,H,k,cx,cy,x,y,r)
        if t.any():far=edt(~t);b=dwindle(b&(far>GAP*k),k)|t
    if any(move) or any(q[1] for q in warp):
        I=np.eye(2)
        for a,e in warp:
            u=np.array([-math.sin(a),math.cos(a)]);v=np.array([u[1],-u[0]]);I=I@(np.outer(u,u)/(1+e)+np.outer(v,v)/(1-e))
        C=np.array([H/2-.5,W/2-.5]);b=affine_transform(b.astype('f4'),I,C-I@(C+np.array([-move[1],move[0]])*k),order=1)
    return b.reshape(size[1],ss,size[0],ss).mean((1,3))
def heading(th):
    """Where the tail is going on the screen at `th`: the angle of its orbit there, and how fast it looks."""
    v=np.cross(AX,D@rot(th).T);return math.atan2(v[1],v[0]),math.hypot(v[0],v[1])
