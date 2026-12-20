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
 return a*[1,-1,-1]+[0,0,H] if name=='lid' else a+[0,0,TRAY_BOTTOM]
paper='#f6f1e8'
tray=mesh('tray'); lid=mesh('lid')
plate=np.fromfile(OUT/'clothing_plate_A_loose.stl',dtype='3f4,(3,3)f4,u2',offset=84)['f1'].astype(float)
def render(which,sc=26):
 w,h=int(sc*55),int(sc*39)
 z=np.full((h,w),-700.,'f'); mat=np.zeros_like(z)
 stack=which=='stack'
 trio=[(tray,1),(lid,2)] if which!='plate' else [(plate,3)]
 if stack:trio.append((plate*[-1,1,-1]+[L,0,TRAY_BOTTOM],3))
 a,b=np.radians((60,-21) if stack else (0,0))
 c,s=np.cos(a),np.sin(a)
 R=np.array([[np.cos(b),np.sin(b),0],[-np.sin(b),np.cos(b),0],[0,0,1]])@np.array([[1,0,0],[0,-c,-s],[0,-s,c]])
 origin=[21.7,15.5,2.8]
 for t,k in trio:raster(((t-origin)@R)*sc+[w/2,h/2,0],z,mat,k)
 occ=np.zeros_like(z)
 for r in [2,5,10,20,50]:
  for phi in np.arange(8)*np.pi/4:
   d=np.roll(z,(round(r*np.sin(phi)),round(r*np.cos(phi))),(0,1))-z
   occ+=np.clip(d/r,0,1)*np.clip(2-d/(r*5),0,1)/8
 dy,dx=np.gradient(gaussian_filter(z,1.0))
 n=np.sqrt(1+dx**2+dy**2)
 light=(.48*dx+.63*dy+.59)/n
 spec=np.maximum((.26*dx+.35*dy+.899)/n,0)**35
 val=(.79+.39*light+.19*spec)*np.exp(-.80*occ)
 if stack:val=(1.08+.28*light+.1*spec)*np.exp(-.36*occ)
 tone=np.array([[0,0,0],[253,224,170],[112,68,49],[112,68,49]])[mat.astype(int)]
 noise=np.random.default_rng(8).normal(0,3.6,z.shape)
 im=Image.fromarray(np.uint8(np.clip(tone*val[:,:,None]+noise[:,:,None]+spec[:,:,None]*23,0,255)))
 mask=Image.fromarray(np.uint8((mat>0)*255))
 bg=Image.new('RGB',im.size,paper)
 bg.paste('#aa9581',(18,23,w+18,h+23),mask.filter(ImageFilter.GaussianBlur(25)))
 bg.paste(im,(0,0),mask)
 return bg

canvas=Image.new('RGB',(2580,881),paper)
d=ImageDraw.Draw(canvas)
def text(x,y,s,size=36,color='#482e25',cn=False):
 font='msyhbd.ttc' if cn else 'bahnschrift.ttf'
 d.text((x,y),s,font=ImageFont.truetype('C:/Windows/Fonts/'+font,size),fill=color)
text(84,46,'OTOLITH    /    C1    BISCUIT',54)
text(1690,60,'CLIP    1.1.2     /     43.4  ×  31.0  ×  14.0 mm',36)
d.line((84,136,2496,136),fill='#bdac99',width=2)
for i,what in enumerate(['front','stack','plate']):
 img=render(what,sc=30)
 canvas.paste(img.resize((860,610),Image.Resampling.LANCZOS),(860*i,147))
 text(88+i*860,767,['01    主机正面','02    合体','03    衣服片外侧'][i],35,'#865134',True)
canvas.save(OUT/'preview.png')
canvas.resize((1290,440),Image.Resampling.LANCZOS).save(OUT/'small.png')
