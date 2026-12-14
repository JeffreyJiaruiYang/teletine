"""Omi pocket slider. Millimetres, XY origin at the enclosure centre."""
from pathlib import Path

import cadquery as cq
import trimesh


OUT = Path(__file__).resolve().parent
WIDTH, LENGTH = 33.0, 54.0
SEAM, TRACK = 7.4, 10.2
TRAVEL = 12.0
MAGNET_D, MAGNET_T = 10.0, 2.0
SCREWS = [(x, y) for x in (-13.3, 13.3) for y in (-23.8, 23.8)]
RESET = (-13.05,-17.7)


def box(x0, x1, y0, y1, z0, z1):
    return cq.Solid.makeBox(x1-x0, y1-y0, z1-z0, cq.Vector(x0, y0, z0))


def round_box(w, l, r, z0, z1):
    return (cq.Workplane("XY").workplane(offset=z0).rect(w, l)
            .extrude(z1-z0).edges("|Z").fillet(r).val())


def disk(x, y, d, z0, z1):
    return cq.Solid.makeCylinder(d/2, z1-z0, cq.Vector(x, y, z0))


def profile(points, y0, y1):
    return cq.Workplane("XZ", origin=(0, y1, 0)).polyline(points).close().extrude(y1-y0).val()


def make_tray():
    outer = round_box(WIDTH, LENGTH, 3.2, 0, SEAM)
    shell = outer.cut(round_box(30.2, 51.2, 2, 1.2, SEAM+.1))
    # Rear stop enters the notch in the track after the slider is inserted.
    shell = shell.fuse(box(-6, 6, 24.5, 26.9, 1.1, 12.3))
    for x, y in SCREWS:
        shell = shell.fuse(disk(x, y, 5.4, 1.1, SEAM).intersect(outer))
        shell = shell.cut(disk(x, y, 1.65, 2.0, SEAM+.1))
    # PCB sits components-up; edge pads leave the underside clear for solder.
    for x in (-13.1, 4.4):
        for y in (-19.8, -4.2):
            shell = shell.fuse(box(x-1, x+1, y-.7, y+.7, 1.1, 2.6))
    for y in (-21.8, -3.05):
        shell = shell.fuse(box(-10, -5, y, y+.65, 1.1, 3.8))
    shell = shell.fuse(box(6.25, 7.45, -13.5, -10.5, 1.1, 3.8))
    shell = shell.cut(box(-18, -13.8, -18.0, -6.0, 1.85, SEAM+.1))
    # Broad low shoulders locate the pouch; the middle remains open for wires.
    for x in (-9, 9):
        for y in (-.6, 21.45):
            shell = shell.fuse(box(x-2,x+2,y,y+1,1.1,3.0))
    # Side ledges support the keeper, entirely outside the battery outline.
    for side in (-1, 1):
        x = side*14.25
        shell = shell.fuse(box(x-1.05, x+1.05, -2.4, 19.8, 1.1, 6.4))
    return shell.clean()


def make_deck():
    deck = round_box(WIDTH, LENGTH, 3.2, SEAM, TRACK)
    deck = deck.cut(box(-6.3, 6.3, 24.25, 27.2, SEAM-.1, TRACK+.1))
    deck = deck.cut(box(-17,-14.5,-18,-6,SEAM-.1,8.85))
    # Recess screw heads below track level; M2 pan heads up to Ø4 x 1.6.
    for x, y in SCREWS:
        deck = deck.cut(disk(x, y, 2.35, SEAM-.1, TRACK+.1))
        deck = deck.cut(disk(x, y, 4.35, TRACK-1.7, TRACK+.1))
    # Reset access, light window and microphone grille over the board end.
    for x, y, d in [(*RESET,4.1), (-13.1,-6.2,2.4),
                     (1.6,-7.45,1.4), (3.3,-7.45,1.4), (5,-7.45,1.4)]:
        deck = deck.cut(disk(x,y,d,SEAM-.1,TRACK+.1))
    deck = deck.cut(disk(*RESET,5.5,SEAM-.1,8.7))
    for y in (3.5, 3.5+TRAVEL):
        deck = deck.cut(disk(0,y,MAGNET_D+.4,SEAM-.1,SEAM+MAGNET_T+.2))
    # Inward chamfers capture the wider foot of the movable tile.
    for sign in (-1, 1):
        rail = [(sign*x, TRACK+z) for x,z in
                [(10.65,-.05),(12.1,-.05),(12.1,2.35),(9.35,2.35),(9.35,1.75),(10.65,.45)]]
        deck = deck.fuse(profile(rail,-5.5,23.9))
    return deck.fuse(box(-10.9,10.9,-6.8,-5.5,TRACK-.05,TRACK+2.1)).clean()


def make_slider():
    z = TRACK+.16
    foot = profile([(-10.22,z),(10.22,z),(10.22,z+.23),(8.95,z+1.5),
                    (8.95,z+3.25),(-8.95,z+3.25),(-8.95,z+1.5),(-10.22,z+.23)],-5.5,12.5)
    tile = foot.intersect(round_box(20.44,18,2.2,z-.05,z+3.4).translate((0,3.5,0)))
    tile = tile.cut(disk(0,3.5,MAGNET_D+.4,z-.1,z+MAGNET_T+.2))
    for x in (-6,-3,0,3,6):
        groove = (cq.Workplane("XY").workplane(offset=z+2.85).center(x,3.5)
                  .slot2D(13,1.15,90).extrude(.55).val())
        tile = tile.cut(groove)
    return tile.clean()


def make_keeper():
    # The plate spans the battery only. Its ears land on the tray ledges.
    # Two downward tabs at the ends of one ledge limit longitudinal movement.
    plate = box(-14.9,14.9,-2.75,21.0,6.4,7.35)
    for y in (-3.55,20.15):
        plate = plate.fuse(box(13.35,14.9,y,y+.8,5.2,7.35))
    return plate.clean()


def check(a,b,label):
    if sum(s.Volume() for s in a.intersect(b).Solids()) > 1e-5:
        raise ValueError("Interference: "+label)


def flipped(s):
    s = s.rotate((0,0,0),(1,0,0),180)
    return s.translate((0,0,-s.BoundingBox().zmin))


def make_reset():
    # Captive button, retained by the upper lip, returned by the onboard switch.
    # Nominal switch top is PCB top + 0.6. The end face can be sanded to fit.
    stem = disk(*RESET,1.8,4.65,8.02)
    flange = disk(*RESET,5.0,8.0,8.65)
    flange = flange.cut(box(-18,-14.82,-22,-13,7.9,8.8))
    return stem.fuse(flange,disk(*RESET,3.55,8.63,11.2)).clean()


def main():
    tray,deck,slide,keeper = make_tray(),make_deck(),make_slider(),make_keeper()
    button = make_reset()
    parts = {"tray":tray,"track":deck,"slider":slide,"keeper":keeper,"rst":button}
    for i,(name,a) in enumerate(parts.items()):
        for other,b in list(parts.items())[i+1:]:
            check(a,b,f"{name}/{other}")
    for y in range(13):
        moving = slide.translate((0,y,0))
        check(moving,tray,"rear stop")
        check(moving,deck,"rail")
    for d in (-.15,TRAVEL+.15):
        stop = deck if d<0 else tray
        assert slide.translate((0,d,0)).intersect(stop).Volume()>.01
    volumes = {"battery":box(-12.7,12.7,.7,21.1,1.4,5.6),
               "PCB":box(-15,6,-20.9,-3.1,2.6,3.8),
               "USB":box(-17,-10,-16.65,-7.35,3.8,7.1),
               "plug boot at wall":box(-21,-15.05,-17.8,-6.2,2.1,8.8)}
    for y in (3.5,15.5):
        volumes[f"fixed magnet {y}"] = disk(0,y,MAGNET_D,SEAM+.05,SEAM+.05+MAGNET_T)
    volumes["moving magnet"] = disk(0,3.5,MAGNET_D,TRACK+.18,TRACK+.18+MAGNET_T)
    for label,s in volumes.items():
        for name,p in parts.items():
            check(s,p,label+"/"+name)
    # 0.25 mm initial gap then 0.25 mm nominal switch travel.
    pressed = button.translate((0,0,-.5))
    for stationary in (tray,deck,volumes["USB"],volumes["plug boot at wall"]):
        check(pressed,stationary,"pressed reset")
    printed = dict(tray=tray, track=deck.translate((0,0,-SEAM)),
                   slider=flipped(slide), keeper=flipped(keeper), rst=flipped(button))
    for name,s in printed.items():
        assert s.isValid() and len(s.Solids())==1
        path = OUT/(name+".stl")
        s.exportStl(str(path),tolerance=.015,angularTolerance=.12)
        mesh = trimesh.load_mesh(path)
        assert mesh.is_volume and len(mesh.split(only_watertight=False))==1
        assert abs(mesh.bounds[0,2])<.001
        print(name, mesh.extents.round(2), "mm")
    assy = cq.Assembly(name="Omi slider")
    for name,s in parts.items():
        assy.add(s,name=name)
    assy.export(str(OUT/"assembly.step"))


if __name__=="__main__":
    main()
