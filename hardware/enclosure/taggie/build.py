"""Otolith / Taggie v1.1.1 non-magnetic pendant. Millimetres. X increases from eye to foot.
Adapted from v23 XIAO seats, acoustic ports, snap joint and reset mechanism.
Run python build.py with CadQuery and ../reference/XIAO-nRF52840 v15.step.
"""
from collections import Counter
from pathlib import Path
import math
import struct

import cadquery as cq

OUT = Path(__file__).resolve().parent
REF = OUT.parent / "reference" / "XIAO-nRF52840 v15.step"

# ============================================================
# SHELL & MECHANICAL PARAMETERS (mm) - uniform 0.20 mm layers
# ============================================================

HEAD, L, W = -4.00, 43.40, 31.0
# Keep the v1.0.1 board seat, lid, USB and battery datums fixed.
LAYER = .20
TRAY_BOTTOM, FLOOR, H = 1.60, 3., 9.60
PCB_FLOOR = TRAY_BOTTOM + 5*LAYER
LID_H, ROLL, CORNER = 3.60, 1.0, 5.4
PCB_STANDOFF, LID_PCB_PLAY, FRONT_LIP_ADD = 7*LAYER, .20, .20
STANDOFF_4 = (16.95, 21.80)
PEN_X0, PEN_X1 = 16.05, 17.85
BAT_LEN, BAT_THICK, RAISE = 27., 5., .40
EYE = (-.20, W/2)
SLOT_W, SLOT_H, SLOT_R = 8., 2.8, .6
FISH_T = 14.0
FISH_POLYS = [
    [(0.0, 50.0), (50.0, 0.0), (50.0, 100.0)],
    [(50.0, 43.0), (157.0, 43.0), (157.0, 57.0), (50.0, 57.0)],
    *[[(x, 10.0), (x + FISH_T, 10.0), (x + FISH_T, 90.0), (x, 90.0)]
      for x in (69.75, 100.0, 130.25)],
    [(157.0, 43.0), (200.0, 0.0), (200.0, 100.0), (157.0, 57.0)],
]

def box(x0, x1, y0, y1, z0, z1):
    return cq.Solid.makeBox(x1 - x0, y1 - y0, z1 - z0, cq.Vector(x0, y0, z0))


def disk(x, y, d, z0, z1):
    return cq.Solid.makeCylinder(d / 2.0, z1 - z0, cq.Vector(x, y, z0))


def rrect(x0, x1, y0, y1, z0, z1, r):
    return (cq.Workplane("XY", origin=((x0 + x1) / 2.0, (y0 + y1) / 2.0, z0))
            .rect(x1 - x0, y1 - y0).extrude(z1 - z0)
            .edges("|Z").fillet(r).val())



def perimeter(z0, z1, inset=0.):
    q = (cq.Workplane("XY", origin=((HEAD+L)/2, W/2, z0))
         .rect(L-HEAD-2*inset, W-2*inset).extrude(z1-z0)
         .edges("|Z").fillet(CORNER-inset))
    if not inset:
        q=q.edges("<Z" if z0==TRAY_BOTTOM else ">Z").fillet(ROLL)
    return q.val()


def shifted_ring(z0, z1, i, j, front_add=0.0):
    outer = rrect(HEAD+i, L - i, i - front_add, W - i, z0, z1, CORNER - i)
    return outer.cut(perimeter(z0 - 0.1, z1 + 0.1, j))


def soften_bore(s, x, y, radius, roll, height=H):
    mid = roll / math.sqrt(2.0)
    cutter = (cq.Workplane("XZ", origin=(x, y, 0))
              .moveTo(0, height - roll)
              .lineTo(radius, height - roll)
              .threePointArc((radius + roll - mid, height - roll + mid), (radius + roll, height))
              .lineTo(radius + roll, height + 0.1)
              .lineTo(0, height + 0.1)
              .close().revolve().val())
    return s.cut(cutter)


def bump(x, seam, pocket=False):
    g = 0.10 if pocket else 0.0
    dz = seam - 4.85
    pts = [(1.35, 5.16 + dz - g), (1.30, 5.16 + dz - g), (0.95 - g, 5.37 + dz - g),
           (0.95 - g, 5.48 + dz + g), (1.30, 5.96 + dz + g), (1.35, 5.96 + dz + g)]
    return cq.Workplane("YZ", origin=(x - 2.4 - g, 0, 0)).polyline(pts).close().extrude(4.8 + 2 * g).val()


def place_xiao(shape):
    return (shape.rotate((0, 0, 0), (1, 0, 0), 90)
            .rotate((0, 0, 0), (0, 0, 1), -90)
            .translate((5.33, 14.0, 4.25)))


def relief(s, xy, z, z_bot):
    b = s.BoundingBox()
    return box(b.xmin - xy, b.xmax + xy, b.ymin - xy, b.ymax + xy, z_bot, b.zmax + z)


def clear(a, b, label):
    if sum(s.Volume() for s in a.intersect(b).Solids()) > 1e-5:
        raise ValueError(label)


def check_mesh(path):
    data = path.read_bytes()
    edges = Counter()
    for _, _, _, *row in struct.iter_unpack("<12fH", data[84:]):
        a, b, c = tuple(row[:3]), tuple(row[3:6]), tuple(row[6:9])
        edges.update(((a, b), (b, c), (c, a)))
    assert all(n == 1 and edges[b, a] == 1 for (a, b), n in edges.items()), path


def fish_world_polys(cx, cy, width):
    s = width / 200.0
    x0 = cx - 100.0 * s
    y0 = cy - 50.0 * s
    return [[(x0 + px * s, y0 + (100.0 - py) * s) for px, py in poly] for poly in FISH_POLYS]


def build_fish_solid(cx, cy, width, z0, z1):
    polys = fish_world_polys(cx, cy, width)
    solids = [cq.Workplane("XY", origin=(0, 0, z0)).polyline(poly).close().extrude(z1 - z0).val() for poly in polys]
    fish = solids[0]
    for s in solids[1:]:
        fish = fish.fuse(s)
    return fish.clean(), polys


def build_enclosure():
    length_gain = BAT_LEN - 25
    thickness_gain = BAT_THICK - 5
    lid_h = H + thickness_gain

    source = cq.importers.importStep(str(REF)).val()
    solids = [place_xiao(s) for s in source.Solids()]
    offset = (PCB_FLOOR + PCB_STANDOFF) - solids[60].BoundingBox().zmin
    solids = [s.translate((0, 0, offset)) for s in solids]

    pcb, usb, shield, switch = solids[60], solids[18], solids[24], solids[25]
    b = pcb.BoundingBox()
    assert abs(b.xlen - 17.78) < 0.01 and abs(b.ylen - 20.955) < 0.01
    assert abs(b.zmin - (PCB_FLOOR + PCB_STANDOFF)) < 1e-4

    usb_face = min((f for f in usb.Faces() if f.geomType() == "PLANE" and abs(f.normalAt().y) > 0.999),
                   key=lambda f: f.Center().y)
    port_bounds = usb_face.outerWire().BoundingBox()
    usb_z0 = port_bounds.zmin - 0.20
    seam = lid_h - LID_H
    port_cx = (port_bounds.xmin + port_bounds.xmax) / 2.0
    port_cz = (port_bounds.zmin + port_bounds.zmax) / 2.0
    port_w = port_bounds.xlen + 0.40
    port_h = port_bounds.zlen + 0.40
    port_r = 1.45
    port = (cq.Workplane("XZ", origin=(port_cx, 1.42, port_cz))
            .rect(port_w, port_h).extrude(3.42)
            .edges("|Y").fillet(port_r).val())
    usb_inside = relief(usb, 0.22, 0.22, usb_z0 - 0.10).intersect(box(0, L, 1.10, W, 0, lid_h))

    cell = box(21.05, 41.05, 2.0, 27.0 + length_gain, FLOOR, FLOOR + BAT_THICK)
    cell_space = box(20.80, 41.30, 1.75, 27.25 + length_gain, FLOOR, FLOOR + BAT_THICK + 0.10 + RAISE)
    cell_space = (cq.Workplane(obj=cell_space)
                  .edges("|Z").fillet(0.50).edges("<Z").fillet(0.14).edges(">Z").fillet(0.25).val())

    pcb_space = box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, FLOOR, max(b.zmax + 0.45, seam + 0.10))
    wire = box(18.45, 23.0, 9.5, 15.6, FLOOR, max(FLOOR + 3.05, seam + 1.40))

    tray = perimeter(TRAY_BOTTOM, seam)
    rim = shifted_ring(seam - 0.08, seam + 1.40, 1.30, 2.60, FRONT_LIP_ADD)
    # Solid bearing land at eye: interrupt the lip and groove between the head snaps.
    rim = rim.cut(box(HEAD-1,HEAD+3,10.8,20.2,seam-.2,seam+2))
    groove = shifted_ring(seam - 0.10, seam + 1.53, 1.18, 2.73, FRONT_LIP_ADD)
    groove = groove.cut(box(HEAD-1,HEAD+3,11.,20.,seam-.2,seam+2))
    lid = perimeter(seam, lid_h).cut(groove)
    assert b.xmin-.20-(EYE[0]+SLOT_H/2) >= 1.1
    for y in (8.0, 21.0):
        for right_end in (False, True):
            def at_end(s):
                s = s.rotate((0, 0, 0), (0, 0, 1), -90).translate((0, y if right_end else (8 if y==8 else 23), 0))
                return s.mirror("YZ", (L / 2.0, 0, 0)) if right_end else s.translate((HEAD, 0, 0))
            rim = rim.fuse(at_end(bump(0, seam)))
            lid = lid.cut(at_end(bump(0, seam, True)))
    tray = tray.fuse(rim)

    for void in (pcb_space, cell_space, wire, usb_inside, port):
        tray, lid = tray.cut(void), lid.cut(void)
    # Remove flimsy 0.27 mm partition wall between PCB and battery
    tray = tray.cut(box(b.xmax - 0.10, 21.10, max(b.ymin - 0.15, 1.75), b.ymax + 0.20, FLOOR, seam + 2.15))
    lid = lid.cut(box(b.xmax - 0.10, 21.10, max(b.ymin - 0.15, 1.75), b.ymax + 0.20, FLOOR, max(b.zmax + 0.45, seam + 0.10)))
    tray = tray.cut(box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, FLOOR, seam + 2.15))
    tray = tray.cut(box(port_bounds.xmin - 0.20, port_bounds.xmax + 0.20, 1.00, usb.BoundingBox().ymax + 0.25, usb_z0 - 0.001, seam + 2.20))

    lid = lid.cut(relief(shield, 0.32, 0.80, usb_z0 - 0.10))
    tray = tray.cut(relief(switch, 0.23, 0.30, usb_z0 - 0.10))
    for i in (25, 33, 52, 53, 54, 55, 59, 76):
        lid = lid.cut(relief(solids[i], 0.23, 0.30, usb_z0 - 0.10))

    flex_top_h = BAT_THICK + 0.10 + RAISE
    channel = (cq.Workplane("XY", origin=(28.75, 10.75, FLOOR))
               .rect(21.5, 10.0).extrude(flex_top_h)
               .edges("|Z").fillet(1.0).edges(">Z").fillet(0.30).val())
    tray = tray.cut(channel).clean()
    lid = lid.cut(channel).clean()


    # Recess only the board footprint. Battery retains its flat, seven-layer floor.
    tray = tray.cut(box(b.xmin-.20,b.xmax+.20,b.ymin-.15,b.ymax+.20,
                        PCB_FLOOR,FLOOR+.05))
    tray = tray.cut(rrect(14.8, 20.5, 3.0, 14., PCB_FLOOR-LAYER, PCB_FLOOR+.05, .65))
    tray = tray.cut(box(5.80, 21.10, b.ymax + 0.18, W - 2.60, FLOOR, seam + 2.15))
    standoff_pts = [
        (3.80, 4.50),
        (8.80, 3.30),
        (3.80, 20.60),
        STANDOFF_4,
    ]
    for sx, sy in standoff_pts:
        assert tray.isInside((sx, sy, PCB_FLOOR - 0.05)), f"Standoff ({sx},{sy}) not on solid tray floor"
        tray = tray.fuse(box(sx - 0.60, sx + 0.60, sy - 0.65, sy + 0.65, PCB_FLOOR - 0.04, b.zmin))

    # Rear PCB stop-rib on top of the back-edge peninsula (X in [PEN_X0, PEN_X1], Y from PCB back to rim):
    # holds the back-right of the PCB from sliding backward & stiffens the peninsula with zero bay overhang!
    tray = tray.fuse(box(PEN_X0, PEN_X1, b.ymax + 0.20, W - 2.60, FLOOR - 0.04, b.zmax + 0.25))

    # Lid retention posts
    for sx in (b.xmin + 1.25, b.xmax - 1.25):
        for sy in (7.80, 17.20):
            if sx > b.center.x and sy < 10.0:
                continue
            lid = lid.fuse(box(sx - 0.58, sx + 0.58, sy - 0.75, sy + 0.75,
                               b.zmax + LID_PCB_PLAY, lid_h - 0.80))

    # LED & dual Mic bores
    for i in (55, 59):
        p = solids[i].BoundingBox().center
        lid = lid.cut(disk(p.x, p.y, 1.45, usb_z0 - 0.1, lid_h + 0.1))
        lid = soften_bore(lid, p.x, p.y, 0.725, 0.16, lid_h)

    mic = solids[77].BoundingBox()
    led_a, led_b = solids[55].BoundingBox().center, solids[59].BoundingBox().center
    mic_cx = (led_a.x + led_b.x) / 2.0
    mic_span = abs(led_a.y - led_b.y)
    chamber = (cq.Workplane("XY", origin=(mic_cx, mic.center.y, mic.zmax + 0.08))
               .slot2D(mic_span + 1.55, 1.55, angle=90).extrude(0.80).val())
    lid = lid.cut(chamber)
    for dy in (-mic_span / 2.0, mic_span / 2.0):
        my = mic.center.y + dy
        lid = lid.cut(disk(mic_cx, my, 1.45, mic.zmax + 0.08, lid_h + 0.1))
        lid = soften_bore(lid, mic_cx, my, 0.725, 0.16, lid_h)

    # Flush integrated RST button
    sw_b = switch.BoundingBox()
    rx, ry = sw_b.center.x, sw_b.center.y
    RST_BORE_D, RST_CAP_D = 2.94, 2.46
    RST_POCKET_D, RST_FLANGE_D = 4.90, 4.20
    RST_CAP_CHAMFER = 0.16
    RST_TAB_W, RST_TAB_H = 0.46, 0.20

    flange_top = lid_h - 1.60
    flange_cone_top = lid_h - 1.80
    # 5 layers for the sloped flare and 2 for the full diameter.
    flange_cone_bot = flange_cone_top - 5*LAYER
    flange_bot = flange_cone_bot - 2*LAYER

    lid_pocket = disk(rx, ry, RST_POCKET_D, usb_z0 - 0.1, flange_top).intersect(
        box(15.95, L, ry-2.05, W, usb_z0 - 0.2, flange_top + 0.1)
    )
    lid = lid.cut(disk(rx, ry, RST_BORE_D, usb_z0 - 0.1, lid_h + 0.1), lid_pocket)
    lid = lid.cut(disk(rx, ry, 1.65, usb_z0 - 0.1, flange_top - 0.40))
    lid = soften_bore(lid, rx, ry, RST_BORE_D / 2.0, 0.16, lid_h)

    tip_z = sw_b.zmax + 0.09
    usb_clear_z = port_bounds.zmax + 0.42
    r_tip, r_cap, r_flg = 0.85, RST_CAP_D / 2.0, RST_FLANGE_D / 2.0
    key_raw = (
        cq.Workplane("XZ", origin=(rx, ry, 0))
        .moveTo(0, tip_z)
        .lineTo(r_tip - 0.10, tip_z).lineTo(r_tip, tip_z + 0.10)
        .lineTo(r_tip, flange_bot).lineTo(r_flg, flange_bot)
        .lineTo(r_flg, flange_cone_bot).lineTo(r_cap, flange_cone_top)
        .lineTo(r_cap, lid_h - RST_CAP_CHAMFER).lineTo(r_cap - RST_CAP_CHAMFER, lid_h)
        .lineTo(0, lid_h).close().revolve(360, (0, 0, 0), (0, 1, 0)).val()
    )
    key = key_raw.cut(box(0, 16.40, 0, W, flange_bot - 0.05, usb_clear_z)).clean()
    # Keep the round face; relieve only the hidden flange by the tray lip.
    key = key.cut(box(rx-3,rx+3,0,ry-1.69,flange_bot-.01,flange_cone_top)).clean()
    rst_tabs = (
        box(rx - RST_TAB_W / 2.0, rx + RST_TAB_W / 2.0, ry + 0.85, ry + 1.90, lid_h - RST_TAB_H, lid_h)
        .fuse(box(rx - RST_TAB_W / 2.0, rx + RST_TAB_W / 2.0, ry - 1.90, ry - 0.85, lid_h - RST_TAB_H, lid_h))
        .clean()
    )

    tray = tray.cut(box(L - 0.62, L + 0.1, 12.0, 17.0, seam - 0.42, seam + 0.02))


    # Recessed Taggie border and horizontal fish mark, face down for FDM.
    border=perimeter(H-.2,H+.1,1.55).cut(perimeter(H-.3,H+.2,2.25))
    border=border.cut(box(3.5,20.2,0,3,H-.3,H+.2))
    fish,_=build_fish_solid(0,0,10.8,H-.2,H+.1)
    fish=fish.rotate((0,0,0),(0,0,1),90).translate((33.,W/2,0))
    border=border.cut(box(HEAD,HEAD+3,10.,21.,H-.3,H+.2))
    x,y=EYE
    bore=rrect(x-SLOT_H/2,x+SLOT_H/2,y-SLOT_W/2,y+SLOT_W/2,TRAY_BOTTOM-1,H+1,SLOT_R)
    def ease_slot(part,z):
        select=cq.selectors.BoxSelector((x-2.,y-4.2,z-.01),(x+2.,y+4.2,z+.01))
        edges=cq.Workplane(obj=part.cut(bore)).edges(select)
        assert edges.size()==8
        return edges.chamfer(.3).val().clean()
    lid=ease_slot(lid.cut(border,fish),H)
    tray=ease_slot(tray,TRAY_BOTTOM)
    lid_shell=lid
    lid_integrated=lid.fuse(key,rst_tabs).clean()
    parts=dict(tray=tray,lid=lid_integrated)
    ring=cq.Solid.makeTorus(7.5,.5,(-7.10,W/2,(H+TRAY_BOTTOM)/2),(0,1,0))
    for name,s in parts.items():
        assert s.isValid() and len(s.Solids())==1, name
        clear(s,ring,"ring vs "+name)
    clear(lid_integrated,tray,"joint")
    assert abs(H-TRAY_BOTTOM-8.)<1e-6
    for datum,n in [(PCB_FLOOR-LAYER,4),(PCB_FLOOR,5),(FLOOR,7),(b.zmin,12),
                    (seam,22),(seam+1.40,29)]:
        assert abs(datum-TRAY_BOTTOM-n*LAYER)<1e-6
    # Exterior roll clips <0.015 mm at two extreme battery corners.
    assert box(21.05,41.05,2.,29.,TRAY_BOTTOM+.02,FLOOR).cut(tray).Volume()<1e-5
    for x,y in standoff_pts:
        post=box(x-.6,x+.6,y-.65,y+.65,PCB_FLOOR,b.zmin)
        assert post.cut(tray).Volume()<1e-6
        assert tray.isInside((x,y,PCB_FLOOR-.01))
    for name, s in (("tray", tray), ("lid", lid_integrated), ("rst", key)):
        clear(s, cell, name + " vs battery")
        for i, comp in enumerate(solids):
            clear(s, comp, f"{name} vs XIAO solid {i}")
    clear(lid_integrated, pcb.translate((0, 0, LID_PCB_PLAY - 0.01)), "PCB vertical play under lid")
    # After releasing the two tabs, sweep lateral travel at each press depth.
    for i in range(16):
        dx,dy=.239*math.cos(i*math.pi/8),.239*math.sin(i*math.pi/8)
        for travel in (0., .09, .20, .35):
            moved=key.translate((dx,dy,-travel))
            for name,body in (("lid",lid_shell),("tray",tray),("USB",usb)):
                clear(moved,body,f"RST vs {name} at {dx},{dy},{travel}")
    assert abs((r_flg-RST_BORE_D/2)-.63)<1e-6
    assert abs((H-flange_bot)/LAYER-16)<1e-6
    assert key.translate((0,0,.50)).intersect(lid_shell).Volume()>1e-5
    clear(key.translate((0, 0, 0.40)), lid_shell, "RST Z anti-fuse gap")
    for travel in (0.0, 0.09, 0.20, 0.35):
        pressed = key.translate((0, 0, -travel))
        clear(pressed, lid_shell, f"RST travel {travel}")
        clear(pressed, usb, "RST vs USB")
        for idx in (26, 27, 28, 29):
            clear(pressed, solids[idx], f"RST vs switch terminal {idx}")
    for dz in (0.25, 0.80, 1.60, 2.50, 4.00):
        clear(tray, usb.translate((0, 0, dz)), f"USB drop-in dz={dz}")
        for idx in (18, 24, 25, 60):
            clear(lid_integrated.translate((0, 0, dz)), solids[idx], f"lid install dz={dz}")
            clear(tray, solids[idx].translate((0, 0, dz)), f"board install dz={dz}")
    plug = (cq.Workplane("XZ", origin=(port_cx, port_bounds.ymin, port_cz))
            .rect(port_w - 0.02, port_h - 0.02).extrude(port_bounds.ymin + 1.0)
            .edges("|Y").fillet(port_r - 0.01).val())
    for name in ("lid", "tray"):
        clear(parts[name], plug, "USB plug entry " + name)
    top = FLOOR + BAT_THICK
    clear(lid, box(20.95, 38.1, 6.85, 14.65, top, top + 0.09), "battery headroom")
    assert lid.translate((0, 0, 0.32)).intersect(tray).Volume() > 0.02, "snap engagement too weak"

    return parts,ring


def export_stl(s, path, flip=False):
    s = s.rotate((0, 0, 0), (1, 0, 0), 180) if flip else s
    s.translate((0, 0, -s.BoundingBox().zmin)).exportStl(str(path), tolerance=0.015, angularTolerance=0.12)
    check_mesh(path)



if __name__=="__main__":
    parts,ring=build_enclosure()
    asm=cq.Assembly(name="Taggie")
    for name,s in parts.items():
        export_stl(s,OUT/(name+".stl"),flip=name=="lid")
        asm.add(s,name=name)
        print(name,s.Volume()/1000,"cm3")
    asm.add(ring,name="REFERENCE_ring_ID14_wire1")
    asm.export(str(OUT/"taggie.step"))
    print("All checks passed")
