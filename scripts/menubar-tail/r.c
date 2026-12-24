#include <math.h>
// v: n*3 verts of 3 floats (px,py,z), nrm: per vertex shade; buffers w*h
void raster(int n,const float*v,const float*s,int w,int h,float*zb,float*sb){
 for(int t=0;t<n;t++){const float*a=v+t*9,*b=a+3,*c=a+6;const float*q=s+t*3;
  float A=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);if(fabsf(A)<1e-6)continue;
  int x0=fmaxf(0,floorf(fminf(a[0],fminf(b[0],c[0])))),x1=fminf(w-1,ceilf(fmaxf(a[0],fmaxf(b[0],c[0]))));
  int y0=fmaxf(0,floorf(fminf(a[1],fminf(b[1],c[1])))),y1=fminf(h-1,ceilf(fmaxf(a[1],fmaxf(b[1],c[1]))));
  for(int y=y0;y<=y1;y++)for(int x=x0;x<=x1;x++){float X=x+.5f,Y=y+.5f;
   float u=((b[0]-X)*(c[1]-Y)-(b[1]-Y)*(c[0]-X))/A,p=((c[0]-X)*(a[1]-Y)-(c[1]-Y)*(a[0]-X))/A,r=1-u-p;
   if(u<-1e-4||p<-1e-4||r<-1e-4)continue;float z=u*a[2]+p*b[2]+r*c[2];
   if(z>zb[y*w+x]){zb[y*w+x]=z;sb[y*w+x]=u*q[0]+p*q[1]+r*q[2];}}}}
