"""Omi magnetic recorder, mm. Positive Y points away from the USB opening."""
from pathlib import Path
from collections import Counter
import struct
from zipfile import ZipFile, ZIP_DEFLATED
import cadquery as cq

OUT = Path(__file__).resolve().parent
L, W, TOP, FLOOR, SEAM = 43.4, 29.0, 9.4, 2.8, 7.2
MX = (L/2-12.2, L/2+5.8)
CY = W/2
BOARD_OFFSET = -2.32
LED2_OFFSET = (0, -2)  # face view, USB facing observer


def box(x0,x1,y0,y1,z0,z1):
    return cq.Solid.makeBox(x1-x0,y1-y0,z1-z0,cq.Vector(x0,y0,z0))


def disk(x,y,d,z0,z1):
    return cq.Solid.makeCylinder(d/2,z1-z0,cq.Vector(x,y,z0))


def outline(z0,z1,inset=0):
    return (cq.Workplane("XY",origin=(L/2,CY,z0))
            .rect(L-2*inset,W-2*inset).extrude(z1-z0)
            .edges("|Z").fillet(3.2-inset).val())


def pcb_point(x,y):
    return L/2-y,CY+BOARD_OFFSET+x


def pcb_box(x0,x1,y0,y1,z0,z1):
    x,y=pcb_point(x0,y1)
    X,Y=pcb_point(x1,y0)
    return box(x,X,y,Y,z0+2,z1+2)


def profile(points,width):
    return (cq.Workplane("XZ",origin=(0,CY+width/2,0))
            .polyline(points).close().extrude(width).val())


def ends(shape):
    return shape,shape.rotate((L/2,CY,0),(L/2,CY,1),180)


def make():
    tray=outline(0,SEAM).cut(outline(FLOOR,SEAM+.1,1.3))
    for x in MX:
        tray=tray.cut(disk(x,CY,10.3,FLOOR-2.2,FLOOR+.1))
    # PCB corner shelves; the perimeter of each magnet stays accessible.
    for x in (-9.4,9.4):
        for y in (2.3,18.25):
            tray=tray.fuse(pcb_box(x-.7,x+.7,y-.65,y+.65,.75,1.8))
    for y in (1.12,19.40):
        for x in (-7,7):
            tray=tray.fuse(pcb_box(x-.75,x+.75,y-.13,y+.13,.75,2.6))
    # Lid exterior and a locally relieved contact-free ceiling above the board.
    lid=outline(SEAM,TOP).cut(pcb_box(-11.1,11.1,.9,19.65,4.9,6.58))
    port=pcb_box(-16,-9.2,4.35,16.15,1.5,7.12)
    tray,lid=tray.cut(port),lid.cut(port)
    rst=pcb_point(-8.55,4.55)
    led=pcb_point(-8.6,16.05)
    holes=[(*rst,3.65),(*led,1.5),(led[0]+LED2_OFFSET[0],led[1]+LED2_OFFSET[1],1.5)]
    holes += [(*pcb_point(x,14.8),1.3) for x in (6.1,7.8,9.45)]
    for x,y,d in holes:
        lid=lid.cut(disk(x,y,d,SEAM-.1,TOP+.1))
    lid=lid.cut(disk(*rst,4.9,SEAM-.1,8.91))
    flange=disk(*rst,4.5,8.22,8.86).cut(pcb_box(-13,0,5.55,8,6,7),
                                              pcb_box(-13,-10.35,1,8,6,7))
    button=flange.fuse(disk(*rst,1.7,5.85,8.28),disk(*rst,3.18,8.8,9.82))
    # Flush lid tongues, outward release. Sloped roots spread the bending load.
    cut=box(-.1,2.05,CY-4.9,CY+4.9,3.05,SEAM+.1)
    lid_relief=box(-.1,1.97,CY-4.9,CY+4.9,SEAM-.1,8.62)
    tongue=profile([(.05,3.72),(.76,3.72),(1.79,4.62),(1.79,4.84),
                    (1.29,4.84),(1.29,8.02),(1.92,8.68),(.05,8.68)],9.2)
    # Hook under a fixed lip. Clearance pocket below gives tool access.
    catch=profile([(1.91,2.85),(2.04,2.85),(2.04,5.75),(1.46,5.75),
                   (1.46,5.02),(1.91,5.02)],9.8)
    for sign in (-1,1):
        y=CY+sign*5.05
        catch=catch.fuse(box(.85,2.04,y-.3,y+.3,FLOOR-.05,5.75))
    for a,b,c,d in zip(ends(cut),ends(catch),ends(tongue),ends(lid_relief)):
        tray=tray.cut(a).fuse(b)
        lid=lid.cut(d).fuse(c)
    plate=outline(0,3.4)
    for x in MX:
        plate=plate.cut(disk(x,CY,10.3,.6,2.8))
    return {k:v.clean() for k,v in dict(tray=tray,lid=lid,rst=button,clothing_plate=plate).items()}


def clear(a,b,label):
    assert sum(v.Volume() for v in a.intersect(b).Solids())<1e-5,label


def verify(p):
    tray,lid,rst,plate=p.values()
    hardware=[pcb_box(-10.5,10.5,1.35,19.15,1.8,3),
              pcb_box(-12,-5.5,5.6,14.9,3,6.3),pcb_box(-4.6,9.9,2.2,18.25,3,6.35),
              pcb_box(-17,-10.55,4.5,16,1.58,7.06),
              box(L/2-.65,L/2+19.35,CY-12.5,CY+12.5,FLOOR,FLOOR+4)]
    for a in (tray,lid,rst,rst.translate((0,0,-.5))):
        for b in hardware:
            clear(a,b,"hardware")
    clear(lid,tray,"assembled clips")
    for b in (rst,rst.translate((0,0,-.5))):
        clear(b,lid,"button travel")
    assert lid.translate((0,0,.45)).intersect(tray).Volume()>.25
    for x in MX:
        magnet=disk(x,CY,10,.65,2.65)
        clear(magnet,plate,"buried magnet")
        for z in (0,.5,2,5):
            clear(magnet.translate((0,0,z)),tray,"inside insertion")
    for s in p.values():
        assert s.isValid() and len(s.Solids())==1


def check_mesh(path):
    data=path.read_bytes()
    edges=Counter()
    for _,_,_,*row in struct.iter_unpack("<12fH",data[84:]):
        a,b,c=tuple(row[:3]),tuple(row[3:6]),tuple(row[6:9])
        edges.update(((a,b),(b,c),(c,a)))
    assert all(n==1 and edges[b,a]==1 for (a,b),n in edges.items()),path


if __name__=="__main__":
    parts=make()
    verify(parts)
    asm=cq.Assembly(name="Omi clip v2")
    for name,shape in parts.items():
        asm.add(shape.translate((0,W+5,0)) if name=="clothing_plate" else shape,name=name)
        if name in ("rst","lid"):
            shape=shape.rotate((0,0,0),(1,0,0),180)
        shape=shape.translate((0,0,-shape.BoundingBox().zmin))
        path=OUT/(name+".stl")
        shape.exportStl(str(path),tolerance=.012,angularTolerance=.1)
        check_mesh(path)
    asm.export(str(OUT/"assembly.step"))
    with ZipFile(OUT/"omi-clip-v2-print.zip","w",ZIP_DEFLATED) as archive:
        for path in [*(OUT/(name+".stl") for name in parts),OUT/"装配说明.md"]:
            archive.write(path,path.name)
