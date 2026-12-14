"""Two serviceable PETG end latches with the v4 M2 pattern. Dimensions in mm."""
from pathlib import Path
import sys

import cadquery as cq
import trimesh

OUT = Path(__file__).resolve().parent
sys.path.insert(0, str(OUT.parent / "slider_v4"))
import build as v4


def end_profile(points, width):
    return (cq.Workplane("YZ", origin=(-width/2,0,0)).polyline(points)
            .close().extrude(width).val())


def at_ends(shape):
    return (shape, shape.rotate((0,0,0),(0,0,1),180))


def make_latch():
    # The root flares towards the floor. The ledge is flat for retention;
    # the upper slope cams the tongue inward when the deck is pressed down.
    return end_profile([(24.35,1.15),(26.75,1.15),(26.75,1.9),(25.95,2.7),
                        (25.95,8.85),(26.75,8.85),(26.75,9.12),(25.78,10.09),
                        (24.9,10.09),(24.9,2.7),(24.35,2.15)], 8)


def make_enclosure():
    tray = v4.make_tray()
    deck = v4.make_deck()
    # Replace the single rear stop with stops flanking the rear release.
    tray = tray.cut(v4.box(-6.05,6.05,24.49,27.01,v4.SEAM,12.4))
    restore = v4.round_box(v4.WIDTH,v4.LENGTH,3.2,v4.SEAM,v4.TRACK)
    deck = deck.fuse(restore.intersect(v4.box(-6.31,6.31,24.24,27.1,v4.SEAM,v4.TRACK)))
    for x in (-8.0,8.0):
        tray = tray.fuse(v4.box(x-1.25,x+1.25,24.5,26.85,1.15,12.3))
        deck = deck.cut(v4.box(x-1.55,x+1.55,24.25,27.1,7.3,12.4))
    release = v4.box(-4.55,4.55,23.6,27.2,1.2,12.4)
    for cut in at_ends(release):
        tray = tray.cut(cut)
    deck_socket = v4.box(-4.4,4.4,23.9,26.22,7.3,10.3)
    window = v4.box(-4.4,4.4,25.95,27.2,8.65,10.3)
    for cut in (*at_ends(deck_socket),*at_ends(window)):
        deck = deck.cut(cut)
    # A short return on each side of the rear opening remains from the v4
    # stop. The full-height release clearance above removes the centre.
    rigid = tray.clean()
    return rigid.fuse(*at_ends(make_latch())).clean(),deck.clean(),rigid


def verify(parts, rigid):
    tray,deck,slider,keeper,button = parts.values()
    for i,(name,shape) in enumerate(parts.items()):
        for other,second in list(parts.items())[i+1:]:
            v4.check(shape,second,name+"/"+other)
    for d in range(13):
        moving = slider.translate((0,d,0))
        v4.check(moving,tray,"slider/tray")
        v4.check(moving,deck,"slider/track")
    for d,stop in [(-.15,deck),(12.15,tray)]:
        assert slider.translate((0,d,0)).intersect(stop).Volume()>.01
    envelopes = [v4.box(-12.7,12.7,.7,21.1,1.4,5.6),v4.box(-15,6,-20.9,-3.1,2.6,3.8),
                 v4.box(-17,-10,-16.65,-7.35,3.8,7.1),v4.box(-21,-15.05,-17.8,-6.2,2.1,8.8),
                 v4.disk(0,3.5,10,7.45,9.45),v4.disk(0,15.5,10,7.45,9.45),
                 v4.disk(0,3.5,10,10.38,12.38)]
    for solid in envelopes:
        for name,p in parts.items():
            v4.check(solid,p,"envelope/"+name)
    for p in (tray,deck,*envelopes[:4]):
        v4.check(button.translate((0,0,-.5)),p,"pressed RST")
    # Rigid-body surrogate for each deflected tongue. Use the head above
    # the seam so the angle at the root does not overstate the head travel.
    head = make_latch().intersect(v4.box(-5,5,23,28,v4.SEAM,11))
    released = head.rotate((0,25.4,2.7),(1,25.4,2.7),6.5)
    for h in at_ends(head):
        assert h.intersect(deck.translate((0,0,.55))).Volume()>.05
    for lift in (0,.2,.5,1,1.5,2,2.5,3,4,5.5):
        lifted = deck.translate((0,0,lift))
        v4.check(lifted,rigid,"lift/rigid tray")
        for h in at_ends(released):
            v4.check(h,lifted,"released head/lifted deck")
            for p in (rigid,keeper,*envelopes[:2]):
                v4.check(h,p,"latch deflection")
    for x,y in v4.SCREWS:
        screw = v4.disk(x,y,4,8.5,10.1).fuse(v4.disk(x,y,2,2.5,8.5))
        for p in (deck,slider,keeper,button):
            v4.check(screw,p,"optional M2 clearance")
        # The pilot retains material for the threads at the bottom and sides.
        pilot = v4.disk(x,y,1.65,2.5,v4.SEAM)
        v4.check(pilot,tray,"pilot bore")
        assert tray.intersect(v4.disk(x,y,2,2.5,v4.SEAM)).Volume()>4.5


def main():
    tray,deck,rigid = make_enclosure()
    parts = dict(tray=tray,track=deck,slider=v4.make_slider(),keeper=v4.make_keeper(),rst=v4.make_reset())
    verify(parts,rigid)
    assembly = cq.Assembly(name="Omi slider v5")
    for name,shape in parts.items():
        assembly.add(shape,name=name)
        printed = shape
        if name=="track":
            printed = shape.translate((0,0,-v4.SEAM))
        elif name!="tray":
            printed = v4.flipped(shape)
        assert printed.isValid() and len(printed.Solids())==1
        path = OUT/(name+".stl")
        printed.exportStl(str(path),tolerance=.015,angularTolerance=.12)
        mesh = trimesh.load_mesh(path)
        assert mesh.is_volume and len(mesh.split(only_watertight=False))==1
        assert abs(mesh.bounds[0,2])<.001
        print(name,mesh.extents.round(2))
    assembly.export(str(OUT/"assembly.step"))


if __name__=="__main__":
    main()
