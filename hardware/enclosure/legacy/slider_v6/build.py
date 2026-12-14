"""Compact snap-fit recorder. Local XY follows the photo (USB left, cell below).
Exports are turned 90 degrees so USB points down and the cell lies on the right.
All sizes in millimetres.
"""
from pathlib import Path
import sys
import cadquery as cq
import trimesh

OUT = Path(__file__).resolve().parent
sys.path.insert(0, str(OUT.parent / "slider_v4"))
from build import box, disk, round_box, flipped, check

SEAM, TRACK = 5.95, 8.55
CELL_Y, PCB_Y = -9.35, 10.25
TRAVEL = 11.2
RST = (-8.55, PCB_Y-5.7)


def outline(inset, z0, z1):
    wide, narrow, end = 14.4-inset, 11.95-inset, 22.4-inset
    pts = [(-wide,-end),(wide,-end),(wide,1.25),(narrow,4.05),
           (narrow,end),(-narrow,end),(-narrow,4.05),(-wide,1.25)]
    return (cq.Workplane("XY").workplane(offset=z0).polyline(pts).close()
            .extrude(z1-z0).edges("|Z").fillet(1.75 if inset==0 else .65).val())


def yz(points,x0,x1):
    return cq.Workplane("YZ",origin=(x0,0,0)).polyline(points).close().extrude(x1-x0).val()


def ends(s):
    return (s,s.rotate((0,0,0),(0,0,1),180))


def tab():
    return yz([(20.15,.75),(22.15,.75),(22.15,1.4),(21.55,2.1),
               (21.55,7.0),(22.13,7.0),(22.13,7.22),(21.45,7.90),
               (20.64,7.90),(20.64,2.1),(20.15,1.55)],-3.1,3.1)


def enclosure():
    tray = outline(0,0,SEAM).cut(outline(1.15,.8,SEAM+.1))
    deck = outline(0,SEAM,TRACK)
    # Reduce the fixed face above the board while preserving the latch lips.
    deck = deck.cut(box(-16,16,1.4,19.5,7.6,9))
    deck = deck.cut(box(-10.85,10.85,1.1,19.5,5.9,6.57))
    port = box(-16,-9.2,PCB_Y-5.9,PCB_Y+5.9,1.5,7.12)
    tray,deck = tray.cut(port),deck.cut(port)
    for y in (2.3,18.25):
        for x in (-9.5,9.5):
            tray = tray.fuse(box(x-.75,x+.75,y-.65,y+.65,.75,1.8))
    # Short edge locators leave the whole middle of the wired edge open.
    for x in (-9.0,9.0):
        for y in (1.0,19.38):
            tray = tray.fuse(box(x-1,x+1,y-.22,y+.09,.75,2.95))
    for y in (-19.77,.89):
        for x in (-8.0,8.0):
            tray = tray.fuse(box(x-1,x+1,y-.15,y+.1,.75,2.2))
    for sign in (-1,1):
        # Ledges support the separate magnet keeper outside the pouch.
        x = sign*13.13
        tray = tray.fuse(box(x-.42,x+.42,-16.0,-2.7,.75,5.16))
    for cut in ends(box(-3.55,3.55,19.72,23,.8,9)):
        tray=tray.cut(cut)
    for cut in (*ends(box(-3.5,3.5,19.72,21.77,5.9,8.7)),
                *ends(box(-3.5,3.5,21.55,23,6.82,8.7))):
        deck=deck.cut(cut)
    for x,y,d in [(*RST,3.65),(-8.6,PCB_Y+5.8,1.8),
                  (6.1,PCB_Y+4.55,1.3),(7.8,PCB_Y+4.55,1.3),(9.45,PCB_Y+4.55,1.3)]:
        deck=deck.cut(disk(x,y,d,5.85,8.65))
    deck=deck.cut(disk(*RST,4.9,5.85,6.91))
    for x in (-TRAVEL/2,TRAVEL/2):
        deck=deck.cut(disk(x,CELL_Y,10.4,5.9,8.0))
    for sign in (-1,1):
        rail = [(CELL_Y+sign*y,TRACK+z) for y,z in
                [(7.45,-.05),(8.75,-.05),(8.75,1.78),(6.63,1.78),(6.63,1.35),(7.45,.45)]]
        deck=deck.fuse(yz(rail,-13.1,13.05))
    deck=deck.fuse(box(-14.25,-12.8,CELL_Y-4,CELL_Y+4,TRACK-.05,TRACK+1.65))
    tray=tray.fuse(box(12.8,14.3,CELL_Y-3,CELL_Y+3,.78,TRACK+1.65))
    deck=deck.cut(box(12.56,14.5,CELL_Y-3.26,CELL_Y+3.26,5.85,10.5))
    rigid=tray.clean()
    return rigid.fuse(*ends(tab())).clean(),deck.clean(),rigid


def slider():
    z=TRACK+.15
    foot=yz([(CELL_Y+y,z+h) for y,h in
             [(-7.14,0),(7.14,0),(7.14,.22),(6.34,1.1),(6.34,2.85),
              (-6.34,2.85),(-6.34,1.1),(-7.14,.22)]],-12.8,1.6)
    tile=foot.intersect(round_box(14.4,14.28,1.4,z-.01,z+3).translate((-5.6,CELL_Y,0)))
    tile=tile.cut(disk(-5.6,CELL_Y,10.4,z-.1,z+2.12))
    for x in (-9.8,-7,-4.2,-1.4):
        tile=tile.cut(box(x-.44,x+.44,CELL_Y-4.9,CELL_Y+4.9,z+2.59,z+3))
    return tile.clean()


def keeper():
    plate=box(-13.08,13.08,-16.23,-2.47,5.16,5.88)
    plate=plate.cut(box(12.55,13.3,CELL_Y-3.28,CELL_Y+3.28,5,6))
    for y in (-16.95,-2.47):
        plate=plate.fuse(box(-13.08,-12.8,y,y+.72,4.2,5.88))
    return plate.clean()


def reset():
    flange=disk(*RST,4.5,6.22,6.86).cut(box(-13,0,5.55,8,6,7),box(-13,-10.35,1,8,6,7))
    return disk(*RST,1.7,3.85,6.28).fuse(flange,disk(*RST,3.18,6.8,8.29)).clean()


def components():
    return dict(pcb=box(-10.5,10.5,1.35,19.15,1.8,3),
                battery=box(-12.5,12.5,-19.35,.65,.8,4.8),
                usb=box(-12,-5.5,PCB_Y-4.65,PCB_Y+4.65,3,6.3),
                shield=box(-4.6,9.9,2.2,18.25,3,6.35))


def orient(s):
    return s.rotate((0,0,0),(0,0,1),90)


def build_parts():
    tray,deck,rigid=enclosure()
    return dict(tray=tray,track=deck,slider=slider(),keeper=keeper(),rst=reset()),rigid


def verify(parts,rigid):
    tray,deck,tile,plate,button=parts.values()
    hardware=components()
    hardware.update(plug=box(-17,-10.55,PCB_Y-5.75,PCB_Y+5.75,1.58,7.06),
                    wire_lane=box(-6,6,.50,1.5,.86,3.05))
    for i,(name,p) in enumerate(parts.items()):
        for other,q in list(parts.items())[i+1:]:
            check(p,q,name+"/"+other)
        for label,q in hardware.items():
            check(p,q,name+"/"+label)
        for x in (-5.6,5.6):
            check(p,disk(x,CELL_Y,10,5.96,7.96),name+"/fixed magnet")
        check(p,disk(-5.6,CELL_Y,10,8.72,10.72),name+"/moving magnet")
    for d in range(15):
        for p in (tray,deck):
            check(tile.translate((TRAVEL*d/14,0,0)),p,"travel")
    for d,p in [(-.2,deck),(TRAVEL+.2,tray)]:
        assert tile.translate((d,0,0)).intersect(p).Volume()>.02
    for p in (deck,tray,*hardware.values()):
        check(button.translate((0,0,-.5)),p,"pressed RST")
    head=tab().intersect(box(-4,4,19,23,SEAM,9))
    released=head.rotate((0,21,2.1),(1,21,2.1),6)
    for h in ends(head):
        assert h.intersect(deck.translate((0,0,.4))).Volume()>.01
    for h in ends(released):
        for p in (hardware['pcb'],hardware['battery'],rigid,plate):
            check(h,p,"release clearance")
        for lift in (0,.3,.7,1.2,1.8,2.6,3.4):
            check(h,deck.translate((0,0,lift)),"release/lift")


def main():
    parts,rigid=build_parts()
    verify(parts,rigid)
    assy=cq.Assembly(name="Omi compact snap slider v6")
    for name,part in parts.items():
        s=orient(part)
        assy.add(s,name=name)
        if name in ("rst","slider","keeper"):
            s=flipped(s)
        else:
            s=s.translate((0,0,-s.BoundingBox().zmin))
        assert s.isValid() and len(s.Solids())==1
        path=OUT/(name+".stl")
        s.exportStl(str(path),tolerance=.012,angularTolerance=.10)
        mesh=trimesh.load_mesh(path)
        assert mesh.is_volume and len(mesh.split(only_watertight=False))==1
        print(name, mesh.extents.round(2),round(mesh.volume))
    assy.export(str(OUT/"assembly.step"))


if __name__=="__main__":
    main()
