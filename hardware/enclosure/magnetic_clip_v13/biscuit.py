"""v13 sandwich biscuit. Run from any directory with CadQuery 2.6.x."""
from pathlib import Path
import math
import sys
import cadquery as cq
import build as v

OUT = Path(__file__).resolve().parent / 'biscuit'
CX, CY = v.L/2, v.W/2
CENTRES = ((9.50,15.50),(27.50,15.50))
DEPTH = .40

def border():
    # Sample the inset path itself, not the longer outer rim. Keep the
    # distance between neighbouring cuts consistent through the corners.
    for i in range(16):
        x = v.CORNER + (v.L-2*v.CORNER)*i/15
        for y in (2.6,v.W-2.6):
            yield x,y,90
    for i in range(11):
        y = v.CORNER + (v.W-2*v.CORNER)*i/10
        for x in (2.6,v.L-2.6):
            yield x,y,0
    for sx in (-1,1):
        for sy in (-1,1):
            yield (CX+sx*(CX-v.CORNER+2.8/math.sqrt(2)),
                   CY+sy*(CY-v.CORNER+2.8/math.sqrt(2)),45*sx*sy)

def tools(z, apertures):
    def wp(x,y):
        return cq.Workplane('XY',origin=(x,y,z-DEPTH))
    def slot(x,y,length,width,angle):
        return wp(x,y).slot2D(length,width,angle).extrude(DEPTH+.1).val()
    def free(x,y,r):
        return all(math.hypot(x-a,y-b) >= r+rad+.58 for a,b,rad in apertures)
    def frame(w,h,r):
        return wp(CX,CY).rect(w,h).extrude(DEPTH+.1).edges('|Z').fillet(r).val()
    fish,_ = v.build_fish_solid(CX,CY,18.8,z-DEPTH,z+.10)
    seal = frame(26.6,14.4,5.4).cut(frame(24.8,12.6,4.5))
    assert fish.distance(seal)>1.1
    cuts=[fish,seal]
    for x,y,a in border():
        if free(x,y,.84):
            cuts.append(slot(x,y,1.68,.86,a))
    def flower(x,y):
        petals=[]
        for a in (45,135,225,315):
            t=math.radians(a)
            px,py=x+1.42*math.cos(t),y+1.42*math.sin(t)
            if not free(px,py,.88):
                return
            petals.append(slot(px,py,1.58,1.00,a))
        cuts.extend(petals)
    def diamond(x,y):
        if free(x,y,1.16):
            cuts.append(wp(x,y).rect(1.62,1.62).extrude(DEPTH+.1)
                        .edges('|Z').fillet(.32).val().rotate((x,y,0),(x,y,1),45))
    for y in (5.86,v.W-5.86):
        for x in (6.20,11.6,CX,v.L-11.6,v.L-6.20):
            flower(x,y)
        for x in (16.94,v.L-16.94):
            diamond(x,y)
    for x in (5.96,v.L-5.96):
        flower(x,CY)
        for y in (10.65,v.W-10.65):
            diamond(x,y)
    for c in cuts[2:]:
        assert c.distance(seal)>.58, c.Center()
    return cuts

def decorate(lid,plate,solids):
    a,b,r=[solids[i].BoundingBox().center for i in (55,59,25)]
    mx=(a.x+b.x)/2
    my=solids[77].BoundingBox().center.y
    dy=abs(a.y-b.y)/2
    apertures=[(a.x,a.y,.885),(b.x,b.y,.885),(mx,my-dy,.885),(mx,my+dy,.885),(r.x,r.y,1.63)]
    def impress(part,z,holes):
        punches=tools(z,holes)
        tool=cq.Compound.makeCompound(punches)
        result=part.cut(tool).clean()
        assert abs(part.Volume()-result.Volume()-tool.Volume()*DEPTH/(DEPTH+.10)) < .001
        return result,len(punches)
    lid,n=impress(lid,v.H,apertures)
    plate,m=impress(plate,v.PLATE_H,[])
    return lid,plate,dict(lid_stamps=n,plate_stamps=m)

def notes(folder,*args):
    v.write_docs(folder,*args)
    path=folder/'装配说明.md'
    text=path.read_text(encoding='utf8')
    text=text[:text.index('5. **夹心')] + """5. **鱼骨夹心饼干**：顶盖、衣服片的鱼骨宽 18.8 mm，独立圆角印框，四瓣花、菱形和短齿边全部下凹 0.40 mm。顶盖为双 LED 孔、双麦孔和复位孔留白。底壳素面作为夹心。建议两片使用同色哑光可可或焦糖色，底壳用奶油白。
   - 顶盖朝下时请检查切片预览，尤其鱼骨头尾的短桥、首层膨胀和压纹开口。磁铁上方的衣服片装饰处剩余 0.80 mm 材料。

""" + text[text.index('## 3D 打印建议'):]
    text=text.replace('苏打饼干内凹面','饼干压纹面').replace('，保证顶部桥接不塌陷、实心突起鱼骨和微凸点表面完美','（未刻纹处）').replace('微凸点','波纹').replace('鱼骨与点阵','鱼骨与花纹')
    path.write_text(text,encoding='utf8')

if __name__=='__main__':
    for length,thickness in ((25,4),(27,5)):
        if len(sys.argv)==1 or str(length) in sys.argv[1:]:
            v.export_variant(OUT,length,thickness,CENTRES,False,'v13-biscuit',decorate=decorate,notes=notes)

