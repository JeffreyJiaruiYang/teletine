from build import *
import numpy as np
from numba import njit
from PIL import Image, ImageDraw, ImageFont, ImageFilter
from scipy.ndimage import gaussian_filter
@njit
def raster(t,z,mat,kind):
 for a,b,c in t:
  u=b-a;v=c-a
  det=u[0]*v[1]-v[0]*u[1]
  if abs(det)<1e-8:continue
  for j in range(max(0,int(min(a[1],b[1],c[1]))),min(len(z),int(max(a[1],b[1],c[1]))+1)):
   for i in range(max(0,int(min(a[0],b[0],c[0]))),min(z.shape[1],int(max(a[0],b[0],c[0]))+1)):
    s=((i-a[0])*v[1]-(j-a[1])*v[0])/det
    h=(u[0]*(j-a[1])-u[1]*(i-a[0]))/det
    if s>=0 and h>=0 and h+s<=1:
     d=a[2]+s*u[2]+h*v[2]
     if d>z[j,i]:z[j,i]=d;mat[j,i]=kind

def mesh(name):
 a=np.fromfile(OUT/(name+'.stl'),dtype='3f4,(3,3)f4,u2',offset=84)['f1']
 if name=='rst':return a*[1,-1,-1]+[0,0,H+.4]
 return a*[1,-1,-1]+[0,0,H] if name=='lid' else a+[0,0,TRAY_BOTTOM]
def tris(s):
 vs,fs=s.tessellate(.04,.18)
 return np.array([v.toTuple() for v in vs])[fs]
metal=[tris(cq.Solid.makeTorus(7.5,.5,(-7.10,W/2,5.8),(0,1,0)))]
for sign in [-1,1]:
 for i in range(9):
  x=-12.85-i*2.42;y=15.5+sign*(1.25+i*1.15)
  metal.append(tris(cq.Solid.makeSphere(1.14,(x,y,5.8),angleDegrees1=-90)))
  metal.append(tris(cq.Solid.makeCylinder(.34,2.7,(x,y,5.8),(-2.42,sign*1.15,0))))
def view(theta,inside=False):
 w,h=1120,1660
 z=np.full((h,w),-500.,'f'); mat=np.zeros_like(z)
 a=np.deg2rad(theta);c,s=np.cos(a),np.sin(a)
 R=np.array([[0,1,0],[c,0,s],[-s,0,c]])
 for k,t in enumerate([mesh('tray')] if inside else [mesh('tray'),np.concatenate([mesh('lid'),mesh('rst')]),np.concatenate(metal)]):
  raster(((t-[19.7,15.5,5.8])@R)*25+[w/2,920,0],z,mat,k+1)
 # Screen space occlusion, including the shallow engraved detail.
 occ=np.zeros_like(z)
 for r in (3,8,18,40,85):
  for phi in np.arange(8)*np.pi/4:
   d=np.roll(z,(round(r*np.sin(phi)),round(r*np.cos(phi))),(0,1))-z
   occ+=np.clip(d/r,0,1)*np.clip(2-d/(r*5),0,1)/8
 dy,dx=np.gradient(gaussian_filter(z,0.65))
 n=np.sqrt(1+dx**2+dy**2)
 light=(.45*dx+.62*dy+.67)/n
 spec=np.maximum((.24*dx+.35*dy+.905)/n,0)**35
 val=(.75+.24*light+.17*spec)*np.exp(-.51*occ)
 color=np.array([[0,0,0],[169,177,179],[219,221,214],[155,159,164]])[mat.astype(int)]
 color[mat==3]=np.minimum(255,70+150*np.maximum(0,light[mat==3,None])+130*spec[mat==3,None])
 im=Image.fromarray(np.uint8(np.clip(color*val[:,:,None],0,255)))
 mask=Image.fromarray(np.uint8((mat>0)*255))
 bg=Image.new('RGB',im.size,'#eeeee9')
 bg.paste('#acafa9',(30,45,w+30,h+45),mask.filter(ImageFilter.GaussianBlur(40)))
 bg.paste(im,(0,0),mask)
 return bg.resize((560,830),Image.Resampling.LANCZOS)
canvas=Image.new('RGB',(1680,1010),'#eeeee9')
for i,angle in enumerate([0,-55,-19]):
 canvas.paste(view(angle,i==2),(560*i,0))
d=ImageDraw.Draw(canvas)
def label(x,y,s,size,col='#263335'):
 d.text((x,y),s,font=ImageFont.truetype('C:/Windows/Fonts/bahnschrift.ttf',size),fill=col)
for i,s in enumerate(['01     FACE','02     USB-C','03     TRAY']):
 label(50+560*i,820,s,20,'#476965')
d.line((50,865,1630,865),fill='#92a19e',width=2)
label(50,898,'OTOLITH   /   TAGGIE   V1.1',46)
label(1100,915,'47.4   ×   31.0   ×   7.6    mm',30)
canvas.save(OUT/'preview.png')



canvas.resize((840,505)).save(OUT/'small.png')
