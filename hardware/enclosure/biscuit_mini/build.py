"""Single 43.4 x 31 x 14 mm clip. Millimetres, assembly axis X. Print flat sides down."""
from pathlib import Path
from collections import Counter
import cadquery as cq
import struct
out=Path(__file__).resolve().parent
def block(l,w,h,x=0,y=0,z=0,r=0):
    p=cq.Workplane().box(l,w,h,centered=(True,True,False))
    if r: p=p.edges('|Z').fillet(r)
    return p.val().translate((x,y,z))
# Constant cross section throughout the crimp and shoulder.
upper=[(0,1.5),(5,1.5),(12,9),(14,9.6),(56,9.6),(58,9),(65,1.5),(70,1.5)]
shape=cq.Workplane('XZ').polyline(upper+[(x,-z) for x,z in reversed(upper)]).close().extrude(18,both=True).val()
pack=shape.cut(block(44.8,32.4,15.2,35,0,-7.6,5.4)).clean()
# Shallow crimp bars and two debossed words.
bars=[block(3.6,1.5,3.8,x,s*(2+3*i),-1.9,.55) for x in (2.5,67.5) for s in (-1,1) for i in range(6)]
pack=pack.fuse(*bars).clean()
def make(s):
    trace=[(-1,0),(14,0)]+[(17+3*i,(-1)**i*.7) for i in range(13)]+[(56,0),(71,0)]
    cut=[(x,y+s*.16) for x,y in trace]+[(71,s*28),(-1,s*28)]
    p=pack.intersect(cq.Workplane().polyline(cut).close().extrude(21,both=True).val())
    word=cq.Workplane().text('BING',10,.7,fontPath='C:/Windows/Fonts/ariblk.ttf',combine=False).val()
    b=word.BoundingBox()
    p=p.cut(word.translate((35-(b.xmax+b.xmin)/2,s*8-(b.ymax+b.ymin)/2,9.15)))
    # Smooth 3 mm friction peg. The seam faces are 0.32 mm apart.
    x=35-26*s
    post=cq.Solid.makeCone(2.17,2.068,3.0,(x,s*.16,0),(0,-s,0))
    hole=cq.Solid.makeCylinder(2.16,3.6,(70-x,0,0),(0,s,0))
    return p.fuse(post).cut(hole).clean()
a,b=make(1),make(-1)
for d in (0,1,2,3,25):
    overlap=a.intersect(b.translate((0,-d,0))).Volume()
    print('overlap',d,overlap)
    assert overlap<1e-6
for x in (35,):
    unit=block(43.4,31,14,x,0,-7,5.4)
    assert all(p.intersect(unit).Volume()<1e-5 for p in (a,b))
parts=[p.rotate((0,0,0),(1,0,0),-s*90).translate((0,0,18)) for p,s in [(a,1),(b,-1)]]
plate=cq.Compound.makeCompound([parts[0],parts[1].translate((0,26,0))])
for name,part in zip(['back','front','BingBing-Mini'],parts+[plate]):
    assert part.isValid() and len(part.Solids())==(2 if part is plate else 1)
    f=out/(name+'.stl')
    part.exportStl(str(f),tolerance=.025,angularTolerance=.1,relative=False)
    edges=Counter()
    for tri in struct.iter_unpack('<12fH',f.read_bytes()[84:]):
        a,b,d=tri[3:6],tri[6:9],tri[9:12]
        edges.update(tuple(sorted(e)) for e in ((a,b),(b,d),(d,a)))
    print(name,part.Volume(),Counter(edges.values()))
    assert set(edges.values())=={2}
