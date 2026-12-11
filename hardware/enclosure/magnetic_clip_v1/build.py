"""Rounded Omi case and matching magnet plate. Coordinates in millimetres."""
from pathlib import Path
import runpy
import cadquery as cq
import trimesh

OUT = Path(__file__).resolve().parent
old = runpy.run_path(str(OUT.parent / "slider_v6" / "build.py"))
box, disk, check = (old[key] for key in ("box", "disk", "check"))
L, W, FLOOR, SEAM, TOP = 44.8, 30.4, 3.6, 8.75, 10.4
MAGNETS = ((10.2, 15.2), (28.2, 15.2))
BODY_SHIFT = (L/2, W/2, 2.8)


def outline(z0, z1, inset=0):
    return old["round_box"](L-2*inset,W-2*inset,3.2-inset,z0,z1).translate((L/2,W/2,0))


def locate(shape):
    return old["orient"](shape).translate(BODY_SHIFT)


def slide_profile(points, x0, x1):
    return old["yz"](points,x0,x1)


def pocket_base(height):
    s=outline(0,height)
    # 45-degree edges capture the sliding strip against the cloth.
    groove=slide_profile([(9.72,-.1),(20.68,-.1),(20.68,0),
                          (21.47,.79),(8.93,.79),(9.72,0)],-1,44.05)
    s=s.cut(groove)
    for x,y in MAGNETS:
        s=s.cut(disk(x,y,10.3,.74,2.94))
    # Finger recess at insertion end and the strip's lateral detent.
    return s.cut(box(-1,2.2,12.1,18.3,-.1,.65),
                 box(41.35,42.65,20.67,21.82,-.01,.79)).clean()


def strip():
    s=slide_profile([(9.92,0),(20.48,0),(21.14,.66),(9.26,.66)],.05,43.8)
    s=s.cut(box(35,44,17.83,18.83,-.1,.8),
            box(.0,1.55,12.5,17.9,-.1,.43))
    bump=(cq.Workplane("XY").polyline([(40.8,20.44),(41.85,21.53),
                                      (42.1,21.53),(43.14,20.44)]).close()
          .extrude(.24).translate((0,0,.41)).val())
    return s.fuse(bump).clean()


def shell():
    bottom=pocket_base(SEAM).cut(outline(FLOOR,SEAM+.1,1.2))
    lid=outline(SEAM,TOP)
    # Keep the battery floor clear for a layer of tape; short pads locate the PCB.
    for x in (4.15,20.1):
        for y in (5.7,24.7):
            bottom=bottom.fuse(box(x-.65,x+.65,y-.75,y+.75,FLOOR-.05,4.6))
    for x in (2.8,21.32):
        for y in (6.2,24.2):
            bottom=bottom.fuse(box(x-.23,x+.23,y-.85,y+.85,FLOOR-.05,5.62))
    for cut in old["ends"](box(-3.55,3.55,19.72,23,.8,9)):
        bottom=bottom.cut(locate(cut))
    for opening in (box(-3.5,3.5,19.72,21.77,5.9,8.7),
                    box(-3.5,3.5,21.55,23,6.82,8.7)):
        lid=lid.cut(*(locate(s) for s in old["ends"](opening)))
    port=locate(box(-16,-9.2,4.35,16.15,1.5,7.12))
    bottom,lid=bottom.cut(port),lid.cut(port)
    lid=lid.cut(locate(box(-10.85,10.85,1.1,19.5,5.8,6.57)))
    for x,y,d in [(*old["RST"],3.65),(-8.6,16.05,1.8),
                  (6.1,14.8,1.3),(7.8,14.8,1.3),(9.45,14.8,1.3)]:
        lid=lid.cut(locate(disk(x,y,d,5.8,9)))
    lid=lid.cut(locate(disk(*old["RST"],4.9,5.8,6.91)))
    rigid=bottom.clean()
    bottom=bottom.fuse(*(locate(s) for s in old["ends"](old["tab"]()))).clean()
    # Lower the exposed part of the original button, retaining its travel and flange.
    button=locate(old["reset"]()).cut(box(15,22,2,11,10.82,12)).clean()
    return bottom,lid.clean(),button,rigid


def parts():
    tray,lid,rst,rigid=shell()
    return dict(tray=tray, lid=lid, rst=rst, clothing_plate=pocket_base(FLOOR),
                magnet_strip=strip()),rigid


def verify(p,rigid):
    tray,lid,button,plate,key=p.values()
    hardware={n:locate(s) for n,s in old["components"]().items()}
    hardware["plug"]=locate(box(-17,-10.55,4.5,16,1.58,7.06))
    hardware["wire"]=locate(box(-6,6,.5,1.5,.86,3.05))
    for i,s in enumerate((tray,lid,button)):
        for q in (tray,lid,button)[i+1:]:
            check(s,q,"case joints")
        for name,q in hardware.items():
            check(s,q,"hardware "+name)
    for s in (tray,lid,*hardware.values()):
        check(button.translate((0,0,-.5)),s,"RST travel")
    for x,y in MAGNETS:
        magnet=disk(x,y,10,.86,2.86)
        for p in (tray,plate,key):
            check(magnet,p,"magnet pocket")
    for p in (tray,plate):
        check(key,p,"magnet strip seated")
        assert key.translate((-1.0,0,0)).intersect(p).Volume()>.002
        assert key.translate((.65,0,0)).intersect(p).Volume()>.002
        # Check entry path with the detent arm evaluated at its pressed width.
        pressed=key.cut(box(40,44,21.05,22,-.1,.8))
        for d in (1,3,5,10,20,30,40,45):
            check(pressed.translate((-d,0,0)),p,"strip entry")
    head=old["tab"]().intersect(box(-4,4,19,23,5.95,9))
    release=head.rotate((0,21,2.1),(1,21,2.1),6)
    for h in old["ends"](head):
        assert locate(h).intersect(lid.translate((0,0,.4))).Volume()>.01
    for dz in (0,.3,.7,1.2,1.8,2.6,3.4,5.5):
        up=lid.translate((0,0,dz))
        check(up,rigid,"lift lid")
        for h in old["ends"](release):
            check(locate(h),up,"release lid")


def main():
    p,rigid=parts()
    verify(p,rigid)
    assy=cq.Assembly(name="Omi magnetic clip")
    for name,s in p.items():
        assy.add(s.translate((0,W+5,0)) if name=="clothing_plate" else s,name=name)
        if name=="rst":
            s=old["flipped"](s)
        elif name in ("tray","clothing_plate"):
            # The rails close upwards with a short bridge over each pocket.
            pass
        else:
            s=s.translate((0,0,-s.BoundingBox().zmin))
        assert s.isValid() and len(s.Solids())==1
        path=OUT/(name+".stl")
        s.exportStl(str(path),tolerance=.013,angularTolerance=.10)
        mesh=trimesh.load_mesh(path)
        assert mesh.is_volume and len(mesh.split(only_watertight=False))==1
        print(name,mesh.extents.round(2))
    assy.add(p["magnet_strip"].translate((0,W+5,0)),name="clothing_strip")
    assy.export(str(OUT/"assembly.step"))


if __name__=="__main__":
    main()
