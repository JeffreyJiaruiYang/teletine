"""Teletine Gen-1 Biscuit (v13) symmetric sandwich-biscuit enclosure, CadQuery 2.6.1.

Run `python build.py` to generate the unified 502025 (200 mAh, 27x20x5 mm) STLs,
STEP assembly, and print zip:
- Overall assembled height: 9.0 mm (3.6 mm scalloped lid + 5.4 mm smooth cream tray;
  stacked with 3.6 mm clothing plate = 12.6 mm).
- Magnets: two Ø10x2 mm magnets XY-centered at 14.0 mm pitch, 0.60 mm tray skin
  + 0.40 mm plate skin (1.00 mm total gap).
- Features: flush print-in-place breakaway RST button (+ standalone rst.stl),
  concentric R1.45 rounded USB-C pill aperture, 0.60 mm elevated PCB standoffs
  with 2.60 mm under-PCB wire bay, and recessed fishbone seals on both outer faces.
"""
import argparse
from collections import Counter
from pathlib import Path
import math
import struct
from zipfile import ZIP_DEFLATED, ZipFile
import cadquery as cq

OUT = Path(__file__).resolve().parent
REF = OUT.parent.parent / "reference" / "XIAO-nRF52840 v15.step"

# ============================================================
# SHELL & MECHANICAL PARAMETERS (mm)
# ============================================================
L, W, H = 43.4, 31.0, 9.2
CORNER, ROLL = 5.4, 1.00
TRAY_BOTTOM = 0.20           # assembled height = H - TRAY_BOTTOM = 9.0 mm (standard 502025 200 mAh battery!)
TRAY_BOTTOM_SKIN = 0.60      # 3 layers of 0.20 mm on tray bottom (+37% magnetic snap for N35; total gap g = 1.00 mm!)
FLOOR = TRAY_BOTTOM + TRAY_BOTTOM_SKIN + 2.20  # 3.00 mm PCB & battery floor datum (magnets stay at Z=0.80..3.00!)
PLATE_H = 3.60               # clothing_plate thickness = top lid thickness (3.60 mm symmetric sandwich biscuit!)
PLATE_BOTTOM_SKIN = 0.40     # 2 layers of 0.20 mm on PEI bed -> smooth slide & easy knife-cut magnet recovery!
PLATE_MAG_TOP = PLATE_BOTTOM_SKIN + 2.20  # 2.60 mm -> pause here to insert magnets (1.00 mm = 5-layer solid roof!)
MAG_DIA = 10.3               # Ø10x2 mm magnet pocket diameter
MAG_KEEPOUT_DIA = 11.5       # solid wall ring preserved around each magnet

PCB_STANDOFF = 0.60          # elevated 0.60 mm PCB standoff bumps (bridges cleanly over magnet & gives 2.60 mm flex bay!)
LID_PCB_PLAY = 0.20          # vertical clearance under lid retention pads
RELIEF_DEPTH = 2.00          # deep 2.00 mm flex/solder bay below FLOOR (2.60 mm under PCB; leaves 0.80 mm = 4 solid layers!)
BAT_LEN, BAT_THICK = 27.0, 5.0  # Standard 502025 (200 mAh, 27x20x5 mm incl. protection board; use 1 mm foam for thinner cells)

# ============================================================
# OTOLITH SOLID FISHBONE LOGO (from otolith_logo.py, 200x100 units)
# ============================================================
FISH_T = 14.0
FISH_POLYS = [
    [(0.0, 50.0), (50.0, 0.0), (50.0, 100.0)],                                      # solid head
    [(50.0, 43.0), (157.0, 43.0), (157.0, 57.0), (50.0, 57.0)],                     # spine
    *[[(x, 10.0), (x + FISH_T, 10.0), (x + FISH_T, 90.0), (x, 90.0)]
      for x in (69.75, 100.0, 130.25)],                                              # 3 solid ribs
    [(157.0, 43.0), (200.0, 0.0), (200.0, 100.0), (157.0, 57.0)],                   # solid tail
]

# ============================================================
# TEXTURE PARAMETERS (aligned to 0.20 mm PLA layers)
# ============================================================
# Side-wall 360-degree continuous subtle soda-cracker scalloped edge (lid & clothing_plate only; tray stays smooth!)
BISCUIT_WAVES = 52           # 52 gentle waves around 139.53 mm perimeter -> pitch 2.68 mm (classic soda cracker!)
BISCUIT_WAVE_AMP = 0.24      # subtle +0.24 mm rounded biscuit edge undulation
BISCUIT_WAVE_EMBED = 0.18    # inner embed depth into shell wall for clean boolean fuse
BISCUIT_WAVE_SAMPLES = 8     # polygon samples per wave (52 * 8 = 416 smooth perimeter vertices)
BISCUIT_BEVEL_Z = 0.28       # 45-deg gentle top/bottom lead-in (zero FDM overhang, silky fingers feel)


# ============================================================
# BASIC PRIMITIVES & CHECKS
# ============================================================
def box(x0, x1, y0, y1, z0, z1):
    return cq.Solid.makeBox(x1 - x0, y1 - y0, z1 - z0, cq.Vector(x0, y0, z0))


def disk(x, y, d, z0, z1):
    return cq.Solid.makeCylinder(d / 2.0, z1 - z0, cq.Vector(x, y, z0))


def perimeter(z0, z1, inset=0.0):
    profile = (cq.Workplane("XY", origin=(L / 2.0, W / 2.0, z0))
               .rect(L - 2 * inset, W - 2 * inset).extrude(z1 - z0)
               .edges("|Z").fillet(CORNER - inset))
    if inset == 0.0:
        edges = ">Z or <Z" if (z0 == 0.0 and z1 <= PLATE_H + 0.01) else ("<Z" if z0 < 1.0 else ">Z")
        profile = profile.edges(edges).fillet(ROLL)
    return profile.val()


def ring(z0, z1, i, j):
    return perimeter(z0, z1, i).cut(perimeter(z0 - 0.1, z1 + 0.1, j))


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
    """Map FISH_POLYS (200x100) into world XY centered at (cx, cy) with given width."""
    s = width / 200.0
    x0 = cx - 100.0 * s
    y0 = cy - 50.0 * s
    return [[(x0 + px * s, y0 + (100.0 - py) * s) for px, py in poly] for poly in FISH_POLYS]


def build_fish_solid(cx, cy, width, z0, z1):
    """Solid union of head, spine, 3 ribs, and tail extruded from z0 to z1."""
    polys = fish_world_polys(cx, cy, width)
    solids = []
    for poly in polys:
        solids.append(cq.Workplane("XY", origin=(0, 0, z0)).polyline(poly).close().extrude(z1 - z0).val())
    fish = solids[0]
    for s in solids[1:]:
        fish = fish.fuse(s)
    return fish.clean(), polys


CX, CY = L/2, W/2
CENTRES = ((14.70, 15.50), (28.70, 15.50))
DEPTH = .40

def biscuit_border():
    # Sample the inset path itself, not the longer outer rim. Keep the
    # distance between neighbouring cuts consistent through the corners.
    for i in range(16):
        x = CORNER + (L-2*CORNER)*i/15
        for y in (2.6,W-2.6):
            yield x,y,90
    for i in range(11):
        y = CORNER + (W-2*CORNER)*i/10
        for x in (2.6,L-2.6):
            yield x,y,0
    for sx in (-1,1):
        for sy in (-1,1):
            yield (CX+sx*(CX-CORNER+2.8/math.sqrt(2)),
                   CY+sy*(CY-CORNER+2.8/math.sqrt(2)),45*sx*sy)

def biscuit_tools(z, apertures):
    def wp(x,y):
        return cq.Workplane('XY',origin=(x,y,z-DEPTH))
    def slot(x,y,length,width,angle):
        return wp(x,y).slot2D(length,width,angle).extrude(DEPTH+.1).val()
    def free(x,y,r):
        return all(math.hypot(x-a,y-b) >= r+rad+.58 for a,b,rad in apertures)
    def frame(w,h,r):
        return wp(CX,CY).rect(w,h).extrude(DEPTH+.1).edges('|Z').fillet(r).val()
    fish,_ = build_fish_solid(CX,CY,18.8,z-DEPTH,z+.10)
    seal = frame(26.6,14.4,5.4).cut(frame(24.8,12.6,4.5))
    assert fish.distance(seal)>1.1
    cuts=[fish,seal]
    for x,y,a in biscuit_border():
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
    for y in (5.86,W-5.86):
        for x in (6.20,11.6,CX,L-11.6,L-6.20):
            flower(x,y)
        for x in (16.94,L-16.94):
            diamond(x,y)
    for x in (5.96,L-5.96):
        flower(x,CY)
        for y in (10.65,W-10.65):
            diamond(x,y)
    for c in cuts[2:]:
        assert c.distance(seal)>.58, c.Center()
    return cuts

def decorate(lid,plate,solids,lid_h):
    a,b,r=[solids[i].BoundingBox().center for i in (55,59,25)]
    mx=(a.x+b.x)/2
    my=solids[77].BoundingBox().center.y
    dy=abs(a.y-b.y)/2
    apertures=[(a.x,a.y,.885),(b.x,b.y,.885),(mx,my-dy,.885),(mx,my+dy,.885),(r.x,r.y,1.69)]
    def impress(part,z,holes):
        punches=biscuit_tools(z,holes)
        tool=cq.Compound.makeCompound(punches)
        result=part.cut(tool).clean()
        assert abs(part.Volume()-result.Volume()-tool.Volume()*DEPTH/(DEPTH+.10)) < .001
        return result,len(punches)
    lid,n=impress(lid,lid_h,apertures)
    plate,m=impress(plate,PLATE_H,[])
    return lid,plate,dict(lid_stamps=n,plate_stamps=m)


# ============================================================
# SCALLOPED BISCUIT RIM
# ============================================================
def rounded_rect_perimeter_segments():
    """Return ordered perimeter segments (straight or quarter-arc) of the L x W rounded-rect (CCW)."""
    r = CORNER
    sx = L - 2 * r
    sy = W - 2 * r
    arc = 0.5 * math.pi * r
    # Start at bottom-left straight start (r, 0), going CCW
    return [
        ("line", (r, 0.0), (L - r, 0.0), (0.0, -1.0), sx),
        ("arc", (L - r, r), r, -math.pi / 2, 0.0, arc),
        ("line", (L, r), (L, W - r), (1.0, 0.0), sy),
        ("arc", (L - r, W - r), r, 0.0, math.pi / 2, arc),
        ("line", (L - r, W), (r, W), (0.0, 1.0), sx),
        ("arc", (r, W - r), r, math.pi / 2, math.pi, arc),
        ("line", (0.0, W - r), (0.0, r), (-1.0, 0.0), sy),
        ("arc", (r, r), r, math.pi, 1.5 * math.pi, arc),
    ]


def eval_perimeter(s_val, segs, total_len):
    """Evaluate (x, y, tx, ty, nx, ny) at arc-length s_val along the rounded rectangle."""
    s = s_val % total_len
    for seg in segs:
        length = seg[-1]
        if s <= length + 1e-9:
            u = max(0.0, min(length, s))
            if seg[0] == "line":
                _, (x0, y0), (x1, y1), (nx, ny), ln = seg
                t = u / ln
                tx, ty = (x1 - x0) / ln, (y1 - y0) / ln
                return x0 + t * (x1 - x0), y0 + t * (y1 - y0), tx, ty, nx, ny
            else:
                _, (cx, cy), r, a0, a1, ln = seg
                ang = a0 + (u / ln) * (a1 - a0)
                nx, ny = math.cos(ang), math.sin(ang)
                tx, ty = -math.sin(ang), math.cos(ang)
                return cx + r * nx, cy + r * ny, tx, ty, nx, ny
        s -= length
    return eval_perimeter(0.0, segs, total_len)


def apply_biscuit_scallop_edge(shape, z0, z1, flat_x_windows=()):
    """Apply a continuous, subtle 360-degree soda-cracker scalloped edge band between z0 and z1.

    Uses a smooth lofted cosine wave (0 -> +BISCUIT_WAVE_AMP) with 45-degree top/bottom bevels
    so it prints with zero overhangs, glides smoothly along slicer walls, and fades flat at USB.
    `flat_x_windows`: list of (x_min, x_max, y_max) regions on the Y=0 edge where the wave fades to 0.
    """
    segs = rounded_rect_perimeter_segments()
    total_len = sum(seg[-1] for seg in segs)
    n_pts = BISCUIT_WAVES * BISCUIT_WAVE_SAMPLES

    def ring_pts(amp_scale):
        pts = []
        for k in range(n_pts):
            s = (k / n_pts) * total_len
            cx, cy, _, _, nx, ny = eval_perimeter(s, segs, total_len)
            # Smooth wave 0..1
            w = 0.5 - 0.5 * math.cos(2.0 * math.pi * BISCUIT_WAVES * (k / n_pts))
            # Fade smoothly to 0 across USB opening window so aperture stays crisp & flush
            fade = 1.0
            for x0, x1, ymax in flat_x_windows:
                if cy <= ymax:
                    margin = 1.8
                    if x0 <= cx <= x1:
                        fade = 0.0
                    elif x0 - margin < cx < x0:
                        t = (x0 - cx) / margin
                        fade = min(fade, 0.5 - 0.5 * math.cos(math.pi * t))
                    elif x1 < cx < x1 + margin:
                        t = (cx - x1) / margin
                        fade = min(fade, 0.5 - 0.5 * math.cos(math.pi * t))
            offset = amp_scale * BISCUIT_WAVE_AMP * w * fade
            pts.append((cx + offset * nx, cy + offset * ny))
        return pts

    def inner_pts():
        pts = []
        for k in range(n_pts):
            s = (k / n_pts) * total_len
            cx, cy, _, _, nx, ny = eval_perimeter(s, segs, total_len)
            pts.append((cx - BISCUIT_WAVE_EMBED * nx, cy - BISCUIT_WAVE_EMBED * ny))
        return pts

    bevel = min(BISCUIT_BEVEL_Z, (z1 - z0) * 0.32)
    z_a = z0 + bevel
    z_b = z1 - bevel

    outer_flush = ring_pts(0.0)
    outer_wave = ring_pts(1.0)
    inner = inner_pts()

    # Build 3 watertight sections (bottom bevel, full wave body, top bevel) and subtract inner core
    outer_bot = (cq.Workplane("XY", origin=(0, 0, z0)).polyline(outer_flush).close()
                 .workplane(offset=bevel).polyline(outer_wave).close().loft(ruled=True).val())
    outer_mid = (cq.Workplane("XY", origin=(0, 0, z_a)).polyline(outer_wave).close()
                 .extrude(z_b - z_a).val())
    outer_top = (cq.Workplane("XY", origin=(0, 0, z_b)).polyline(outer_wave).close()
                 .workplane(offset=bevel).polyline(outer_flush).close().loft(ruled=True).val())
    core = (cq.Workplane("XY", origin=(0, 0, z0 - 0.1)).polyline(inner).close()
            .extrude((z1 - z0) + 0.2).val())

    band = outer_bot.fuse(outer_mid, outer_top).cut(core).clean()
    return shape.fuse(band).clean(), BISCUIT_WAVES


# ============================================================
# CORE ENCLOSURE BUILDER
# ============================================================
def build_enclosure(length=27, thickness=5, centres=CENTRES, x_centered=True, with_textures=True):
    """Build all 4 parts + verification for the standard 502025 (200 mAh) Biscuit enclosure."""
    length_gain = length - 25
    thickness_gain = thickness - 5
    lid_h = H + thickness_gain  # 9.20 mm (assembled 9.00 mm) for standard 502025 (27x20x5 mm)

    # 1. Load & position Seeed XIAO nRF52840 Sense STEP at PCB_STANDOFF above FLOOR
    source = cq.importers.importStep(str(REF)).val()
    solids = [place_xiao(s) for s in source.Solids()]
    offset = (FLOOR + PCB_STANDOFF) - solids[60].BoundingBox().zmin
    solids = [s.translate((0, 0, offset)) for s in solids]

    pcb, usb, shield, switch = solids[60], solids[18], solids[24], solids[25]
    b = pcb.BoundingBox()
    assert abs(b.xlen - 17.78) < 0.01 and abs(b.ylen - 20.955) < 0.01
    assert abs(b.zmin - (FLOOR + PCB_STANDOFF)) < 1e-4

    # USB face & precision concentric rounded USB-C aperture (matches XIAO R1.25 + 0.20 mm gap -> R1.45 pill!)
    usb_face = min((f for f in usb.Faces() if f.geomType() == "PLANE" and abs(f.normalAt().y) > 0.999),
                   key=lambda f: f.Center().y)
    port_bounds = usb_face.outerWire().BoundingBox()
    assert abs(port_bounds.xlen - 8.94) < 0.01 and abs(port_bounds.zlen - 3.21) < 0.01
    usb_z0 = port_bounds.zmin - 0.20
    # Match top lid biscuit crust thickness EXACTLY to clothing_plate (PLATE_H = 3.60 mm)!
    # Middle smooth tray becomes the symmetric sandwich cream filling (5.40 mm for standard 502025).
    seam = lid_h - PLATE_H
    port_cx = (port_bounds.xmin + port_bounds.xmax) / 2.0
    port_cz = (port_bounds.zmin + port_bounds.zmax) / 2.0
    port_w = port_bounds.xlen + 0.40   # 9.34 mm (0.20 mm clearance per side)
    port_h = port_bounds.zlen + 0.40   # 3.61 mm (0.20 mm clearance top & bottom)
    port_r = 1.45                      # exact concentric offset of XIAO USB-C R1.25 + 0.20 mm!
    port = (cq.Workplane("XZ", origin=(port_cx, 1.42, port_cz))
            .rect(port_w, port_h).extrude(3.42)
            .edges("|Y").fillet(port_r).val())
    usb_inside = relief(usb, 0.22, 0.22, usb_z0 - 0.10).intersect(box(0, L, 1.10, W, 0, lid_h))

    # 2. Standard 502025 (200 mAh, 27x20x5 mm) battery envelope & tight 5.10 mm cavity (5.0 mm max spec + 0.10 mm play -> Z=8.10)
    cell = box(21.05, 41.05, 2.0, 27.0 + length_gain, FLOOR, FLOOR + thickness)
    cell_space = box(20.80, 41.30, 1.75, 27.25 + length_gain, FLOOR, FLOOR + thickness + 0.10)
    cell_space = (cq.Workplane(obj=cell_space)
                  .edges("|Z").fillet(0.50).edges("<Z").fillet(0.14).edges(">Z").fillet(0.25).val())

    # Generous XY play (0.20 mm) around PCB so it drops in effortlessly without binding
    pcb_space = box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, FLOOR, max(b.zmax + 0.45, seam + 0.10))
    wire = box(18.45, 23.0, 9.5, 15.6, FLOOR, max(FLOOR + 3.05, seam + 1.40))

    # 3. Tray & lid shells with snap-fit rim (all Z heights parametric to seam & lid_h!)
    tray = perimeter(TRAY_BOTTOM, seam)
    rim = ring(seam - 0.08, seam + 1.40, 1.30, 2.60)
    lid = perimeter(seam, lid_h).cut(ring(seam - 0.10, seam + 1.53, 1.18, 2.73))
    for y in (8.0, 21.0):
        for right_end in (False, True):
            def at_end(s):
                s = s.rotate((0, 0, 0), (0, 0, 1), -90).translate((0, y, 0))
                return s.mirror("YZ", (L / 2.0, 0, 0)) if right_end else s
            rim = rim.fuse(at_end(bump(0, seam)))
            lid = lid.cut(at_end(bump(0, seam, True)))
    tray = tray.fuse(rim)

    for void in (pcb_space, cell_space, wire, usb_inside, port):
        tray, lid = tray.cut(void), lid.cut(void)
    # Open-top vertical drop-in clearance on tray's inner rim for PCB + USB-C shell (keeps outer Y<1.10 rounded USB bezel!)
    tray = tray.cut(box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, FLOOR, seam + 2.15))
    tray = tray.cut(box(port_bounds.xmin - 0.20, port_bounds.xmax + 0.20, 1.10, usb.BoundingBox().ymax + 0.25, usb_z0 - 0.001, seam + 2.20))

    # Component clearances inside tray & lid
    lid = lid.cut(relief(shield, 0.32, 0.80, usb_z0 - 0.10))
    tray = tray.cut(relief(switch, 0.23, 0.30, usb_z0 - 0.10))
    for i in (25, 33, 52, 53, 54, 55, 59, 76):
        lid = lid.cut(relief(solids[i], 0.23, 0.30, usb_z0 - 0.10))

    # Wire crossing corridor across partition (leaves 1.10 mm solid lid roof, 0.70 mm under 0.40 mm stamp!)
    flex_top_h = thickness + 0.10  # 5.10 -> Z=8.10
    channel = (cq.Workplane("XY", origin=(28.75, 10.75, FLOOR))
               .rect(21.5, 10.0).extrude(flex_top_h)
               .edges("|Z").fillet(1.0).edges(">Z").fillet(0.30).val())
    tray = tray.cut(channel).clean()
    lid = lid.cut(channel).clean()

    # 4. Magnet pockets in tray (bottom skin = 0.60 mm = 3 layers -> +37% N35 magnetic snap!)
    for mx, my in centres:
        tray = tray.cut(disk(mx, my, MAG_DIA, FLOOR - 2.20, FLOOR + 0.02))

    # 5. Deepened 2.00 mm generous flex/solder relief bay around BOTH centered magnets!
    #    Gives 2.20 mm total clearance under PCB (swallows ~2 mm battery flex bulge) with 0.80 mm (4 layers) solid floor.
    def groove(x0, x1, y0, y1):
        return (cq.Workplane("XY", origin=((x0 + x1) / 2.0, (y0 + y1) / 2.0, FLOOR - RELIEF_DEPTH))
                .rect(x1 - x0, y1 - y0).extrude(RELIEF_DEPTH + 0.02)
                .edges("|Z").fillet(0.80).edges("<Z").fillet(0.18).val())

    bat_void = groove(20.85, 27.20, 2.0, 1.8 + length).fuse(
        groove(20.85, 40.95, 2.0, 6.20),
        groove(20.85, 35.50, 2.0, 12.20),
    )
    pcb_void = (cq.Workplane("XY", origin=(0, 0, FLOOR - RELIEF_DEPTH))
                .polyline([(10.4, 2.05), (22.2, 2.05), (22.2, 19.0), (10.4, 19.0)])
                .close().extrude(RELIEF_DEPTH + 3.0)
                .edges("|Z").fillet(0.50).edges("<Z").fillet(0.18).val())
    combined_relief = bat_void.fuse(pcb_void)
    for mx, my in centres:
        combined_relief = combined_relief.cut(disk(mx, my, MAG_KEEPOUT_DIA, FLOOR - RELIEF_DEPTH - 0.2, 7.0))
    tray = tray.cut(combined_relief).clean()

    # Verify both battery and under-PCB reliefs reach full 2.00 mm depth around magnets
    for px, py in ((13.0, 3.5), (13.0, 7.5), (17.0, 6.0), (19.0, 9.0), (20.7, 8.0), (22.0, 6.0), (22.0, 15.5), (30.0, 4.0)):
        assert tray.isInside((px, py, FLOOR - RELIEF_DEPTH - 0.02)), (px, py)
        assert not tray.isInside((px, py, FLOOR - RELIEF_DEPTH + 0.02)), (px, py)
    assert tray.isInside((37.0, 20.0, FLOOR - 0.01))

    # 6. Restored 0.20 mm PCB standoff pads (all 4 verified on solid FLOOR outside magnet & cable cutouts!)
    standoff_pts = [
        (3.80, 4.50),   # left-front (near USB)
        (8.80, 3.30),   # mid-front (left of 10.6 cable relief)
        (3.80, 20.60),  # left-far
        (19.08, 21.20), # right-far (clear of magnet even at P=14.0 mm!)
    ]
    for sx, sy in standoff_pts:
        # Confirm solid floor beneath pad center before fusing
        assert tray.isInside((sx, sy, FLOOR - 0.05)), f"Standoff ({sx},{sy}) not on solid floor"
        tray = tray.fuse(box(sx - 0.60, sx + 0.60, sy - 0.65, sy + 0.65, FLOOR - 0.04, b.zmin))

    # Lid retention posts extending down from lid roof to b.zmax + LID_PCB_PLAY (never pinches PCB!)
    for sx in (b.xmin + 1.25, b.xmax - 1.25):
        for sy in (7.80, 17.20):
            if sx > b.center.x and sy < 10.0:
                continue
            lid = lid.fuse(box(sx - 0.58, sx + 0.58, sy - 0.75, sy + 0.75,
                               b.zmax + LID_PCB_PLAY, lid_h - 0.80))

    # 7. LED & aligned dual Mic bores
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

    # 8. Flush RST button & print-in-place breakaway bore (0.30 mm bore / 0.35 mm pocket / 0.50 mm Z anti-stick!)
    sw_b = switch.BoundingBox()
    rx, ry = sw_b.center.x, sw_b.center.y
    RST_BORE_D = 3.06          # Ø3.06 bore vs Ø2.46 cap -> 0.30 mm radial print-in-place clearance
    RST_CAP_D = 2.46
    RST_POCKET_D = 4.50        # Ø4.50 pocket vs Ø3.80 flange -> 0.35 mm radial anti-stick clearance
    RST_FLANGE_D = 3.80
    RST_CAP_CHAMFER = 0.16     # 45° flush top chamfer (Layer-1 gap = 0.62 mm, immune to elephant's foot!)
    RST_TAB_W = 0.46           # 1 extrusion line wide (always sliced cleanly on 0.4 mm nozzle)
    RST_TAB_H = 0.20           # exact 1 layer high (0.20 mm) -> snaps cleanly on first fingernail press!

    flange_top = lid_h - 1.60          # z_print = 1.60 mm (exact Layer 8)
    flange_cone_top = lid_h - 1.80     # z_print = 1.80 mm -> 0.50 mm (2.5 layers!) vertical gap at bore edge r=1.53
    flange_cone_bot = flange_cone_top - (RST_FLANGE_D - RST_CAP_D) / 2.0  # exact 45° self-supporting bevel
    flange_bot = flange_cone_bot - 0.40

    lid_pocket = disk(rx, ry, RST_POCKET_D, usb_z0 - 0.1, flange_top).intersect(
        box(15.95, L, 0, W, usb_z0 - 0.2, flange_top + 0.1)
    )
    lid = lid.cut(disk(rx, ry, RST_BORE_D, usb_z0 - 0.1, lid_h + 0.1), lid_pocket)
    lid = lid.cut(disk(rx, ry, 1.65, usb_z0 - 0.1, flange_top - 0.40))
    lid = soften_bore(lid, rx, ry, RST_BORE_D / 2.0, 0.16, lid_h)

    # Revolve flush RST button (flat at Z = lid_h on PEI bed, 45° self-supporting internal flange, zero overhang!)
    tip_z = sw_b.zmax + 0.09
    usb_clear_z = port_bounds.zmax + 0.42
    r_tip = 0.85
    r_cap = RST_CAP_D / 2.0
    r_flg = RST_FLANGE_D / 2.0
    key_raw = (
        cq.Workplane("XZ", origin=(rx, ry, 0))
        .moveTo(0, tip_z)
        .lineTo(r_tip - 0.10, tip_z)
        .lineTo(r_tip, tip_z + 0.10)
        .lineTo(r_tip, flange_bot)
        .lineTo(r_flg, flange_bot)
        .lineTo(r_flg, flange_cone_bot)
        .lineTo(r_cap, flange_cone_top)
        .lineTo(r_cap, lid_h - RST_CAP_CHAMFER)
        .lineTo(r_cap - RST_CAP_CHAMFER, lid_h)
        .lineTo(0, lid_h)
        .close()
        .revolve(360, (0, 0, 0), (0, 1, 0))
        .val()
    )
    # Hidden D-flat (X >= 16.40) below usb_clear_z gives >= 0.26 mm anti-stick clearance from lid USB wall (X=16.14)!
    key = key_raw.cut(box(0, 16.40, 0, W, flange_bot - 0.05, usb_clear_z)).clean()

    # Two tiny Layer-1 (0.20 mm) radial breakaway filaments along ±Y anchoring built-in RST inside lid.stl
    rst_tabs = (
        box(rx - RST_TAB_W / 2.0, rx + RST_TAB_W / 2.0, ry + 0.85, ry + 1.90, lid_h - RST_TAB_H, lid_h)
        .fuse(box(rx - RST_TAB_W / 2.0, rx + RST_TAB_W / 2.0, ry - 1.90, ry - 0.85, lid_h - RST_TAB_H, lid_h))
        .clean()
    )

    # Underside pry recess at right end
    pry_box = box(L - 0.62, L + 0.1, 12.0, 17.0, seam - 0.42, seam + 0.02)
    tray = tray.cut(pry_box)

    # 9. Clothing plate (contact face Z=0 on PEI bed with 0.40 mm easy-recovery skin; top roof 1.00 mm)
    plate = perimeter(0.0, PLATE_H)
    for mx, my in centres:
        plate = plate.cut(disk(mx, my, MAG_DIA, PLATE_BOTTOM_SKIN, PLATE_MAG_TOP))

    tray, lid, plate = tray.clean(), lid.clean(), plate.clean()

    # 10. Apply recessed fishbone seals + subtle scalloped biscuit edges on lid & plate (smooth cream tray!)
    stats = {}
    if with_textures:
        lid, plate, stats = decorate(lid, plate, solids, lid_h)

        # Fade lid biscuit scallops flat cleanly across the USB-C opening on Y=0
        usb_flat = [(port_bounds.xmin - 0.65, port_bounds.xmax + 0.65, 1.5)]
        # Lid scalloped biscuit crust band (just above seam to just below top R1.15 roll fillet)
        lid, stats["lid_edge_waves"] = apply_biscuit_scallop_edge(
            lid, z0=seam + 0.15, z1=lid_h - ROLL - 0.08, flat_x_windows=usb_flat
        )
        lid = lid.cut(port).clean()  # Keep USB aperture 100% clear of inner wave embed!
        # Clothing plate scalloped biscuit crust band (cleanly along equatorial wall between R1.15 fillets)
        plate, stats["plate_edge_waves"] = apply_biscuit_scallop_edge(
            plate, z0=ROLL + 0.02, z1=PLATE_H - ROLL - 0.02
        )
        # Tray stays 100% smooth like sandwich biscuit cream filling!
        stats["tray_edge"] = "smooth_cream"

    # Keep lid_shell (without built-in RST) for strict anti-fuse clearance & travel checks,
    # then fuse built-in flush RST + 2 Layer-1 breakaway filaments into lid.stl!
    lid_shell = lid
    lid_integrated = lid_shell.fuse(key, rst_tabs).clean()
    parts = dict(tray=tray, lid=lid_integrated, rst=key, clothing_plate=plate)

    # ============================================================
    # AUTOMATED GEOMETRIC VERIFICATION
    # ============================================================
    for name, s in parts.items():
        assert s.isValid() and len(s.Solids()) == 1, f"{name} invalid or multi-solid ({len(s.Solids())})"
    clear(lid_integrated, tray, "lid vs tray joint")
    for name, s in (("tray", tray), ("lid", lid_integrated), ("rst", key)):
        clear(s, cell, name + " vs battery")
        for i, comp in enumerate(solids):
            clear(s, comp, f"{name} vs XIAO solid {i}")
    # Verify 0.20 mm vertical PCB play under lid!
    clear(lid_integrated, pcb.translate((0, 0, LID_PCB_PLAY - 0.01)), "PCB vertical play under lid")
    # Verify RST print-in-place anti-stick clearance (>= 0.25 mm XY in all directions & >= 0.40 mm Z!)
    for dx, dy in ((0.25, 0), (-0.25, 0), (0, 0.25), (0, -0.25)):
        clear(key.translate((dx, dy, 0)), lid_shell, f"RST print-in-place XY gap ({dx},{dy})")
    clear(key.translate((0, 0, 0.40)), lid_shell, "RST print-in-place Z anti-fuse gap")
    # Verify RST button travel (after snapping the 2 Layer-1 filaments, or using standalone rst.stl)
    for travel in (0.0, 0.09, 0.20, 0.35):
        pressed = key.translate((0, 0, -travel))
        clear(pressed, lid_shell, f"RST travel {travel}")
        clear(pressed, usb, "RST vs USB")
        for idx in (26, 27, 28, 29):
            clear(pressed, solids[idx], f"RST vs switch terminal {idx}")
    # Verify vertical installation paths (both lid over XIAO and XIAO USB-C dropping straight into rounded tray cradle!)
    for dz in (0.25, 0.80, 1.60, 2.50, 4.00):
        clear(tray, usb.translate((0, 0, dz)), f"USB drop-in tray dz={dz}")
        for idx in (18, 24, 25, 60):
            clear(lid_integrated.translate((0, 0, dz)), solids[idx], f"lid install dz={dz}")
            clear(tray, solids[idx].translate((0, 0, dz)), f"board install dz={dz}")
    # Verify concentric rounded USB-C plug entry (9.32 x 3.59 mm, R1.44 -> uniform 0.19 mm clearance around USB-C!)
    plug = (cq.Workplane("XZ", origin=(port_cx, port_bounds.ymin, port_cz))
            .rect(port_w - 0.02, port_h - 0.02).extrude(port_bounds.ymin + 1.0)
            .edges("|Y").fillet(port_r - 0.01).val())
    for name in ("lid", "tray"):
        clear(parts[name], plug, "USB plug entry " + name)
    # Verify battery headroom (0.10 mm slip clearance above full 5.00 mm 502025 spec)
    top = FLOOR + thickness
    clear(lid, box(20.95, 38.1, 6.85, 14.65, top, top + 0.09), "battery headroom")
    # Verify snap engagement
    assert lid.translate((0, 0, 0.32)).intersect(tray).Volume() > 0.02, "snap engagement too weak"
    # Verify Y symmetry (always required so contact-to-contact flip aligns!), plus X symmetry if x_centered
    for mx, my in centres:
        assert abs(my - W / 2.0) < 1e-6, f"magnet Y={my} not centered on W={W}"
        check_pts = [(mx, my), (mx, W - my)]
        if x_centered:
            check_pts += [(L - mx, my), (L - mx, W - my)]
        for px, py in check_pts:
            assert any(abs(px - a) + abs(py - b) < 1e-6 for a, b in centres), "magnet symmetry mismatch"
            for s, z in ((tray, FLOOR - 2.20), (plate, PLATE_BOTTOM_SKIN)):
                assert s.isInside((px, py, z - 0.02)) and not s.isInside((px, py, z + 0.02)), "magnet skin depth"
            assert plate.isInside((px, py, PLATE_MAG_TOP + 0.02)) and not plate.isInside((px, py, PLATE_MAG_TOP - 0.02))

    return parts, solids, cell, stats


def write_docs(folder, length, thickness, centres, x_centered, version_label, extra_note=""):
    (mx1, my1), (mx2, my2) = centres
    pitch = abs(mx2 - mx1)
    align_desc = (
        f"左右、远近完全居中（距左短边 `{mx1:.2f} mm`、距右短边 `{L - mx2:.2f} mm`、中心距 `{pitch:.2f} mm`，短边居中 `Y = {my1:.2f} mm`）"
        if x_centered else
        f"保留 v11 左右偏置（距左短边 `{mx1:.2f} mm`、距右短边 `{L - mx2:.2f} mm`、中心距 `{pitch:.2f} mm`），**远近（短边）已严格居中 `Y = {my1:.2f} mm`**"
    )
    flip_desc = (
        "两片接触面对贴时，正吸与平面旋转 180° 四边均完全对齐。"
        if x_centered else
        "两片接触面对贴（沿 USB/远边轴翻转合拢）时，**四边完全对齐**，彻底解决 v11 远近偏 1 mm 导致翻转错位 2 mm 的问题。"
    )
    (folder / "装配说明.md").write_text(f"""# Teletine 一代「饼干」磁力推牌外壳 · {version_label}（标准 502025 / 200 mAh 电池版）

> **📥 直接下载可打印 STL（免装 CadQuery）**：本仓库仅保存参数化构建脚本 `build.py`，已导出校验好的 `.stl` 打印打包文件 **`teletine-v13-biscuit-502025-print.zip`** 请前往 **[GitHub Releases](https://github.com/JeffreyJiaruiYang/teletine/releases)** 直接下载。

## 统一坐标系约定（后续沟通基准）

将设备**顶盖朝上、USB-C 口朝向自己**放置：
- **+X（长边 `0 → 43.4 mm`，中心 `21.7`）**：左（主板仓）→ 右（电池仓）。
- **+Y（短边 `0 → 31.0 mm`，中心 `15.5`）**：近（USB 开口边 `Y=0`）→ 远（无孔长边 `Y=31.0`）。
- **+Z（厚度 `0 → {H - TRAY_BOTTOM:.1f} mm`）**：磁吸滑动接触面（`Z=0`）→ 顶盖外表面（`Z={H - TRAY_BOTTOM:.1f}`）。
- **对称夹心比例**：顶盖饼干皮 **`{PLATE_H:.1f} mm`** + 中间光滑夹心底壳 **`{H - TRAY_BOTTOM - PLATE_H:.1f} mm`** + 衣服背片饼干皮 **`{PLATE_H:.1f} mm`**（三片合体总厚 **`{H - TRAY_BOTTOM + PLATE_H:.1f} mm`**）。

## 本版核心改动

1. **统一采用 `502025`（200 mAh，含保护板约 27 × 20 × 5 mm）单标准电池仓**：与 XIAO 主板背面高度齐平，去掉顶部冗余走线空隙，整机瘦身至 **`{H - TRAY_BOTTOM:.1f} mm`**；如需兼容更薄的 4 mm 小电池，在电池背面垫一层 `1 mm` 薄泡棉即可。
2. **磁铁布局**：两枚 Ø10 × 2 mm 磁铁位于 `({mx1:.2f}, {my1:.2f})` 与 `({mx2:.2f}, {my2:.2f})`，{align_desc}。{extra_note}
3. **磁铁薄皮强吸方案（总隔距 `1.00 mm`，N35 吸力提升 +37%）**：
   - **主壳底面蒙皮减薄至 `0.60 mm`**（3 层 `0.20 mm` PLA，不透印且吸力大幅增强；磁铁从内部放入用薄胶带固定，撕胶带即可随时无损回收）。
   - **衣服端背片底面蒙皮 `0.40 mm`**（仅 2 层 PLA，紧贴 PEI 打印平整耐磨；回收磁铁时用美工刀从底面轻轻划开即可无损取出）；**顶面保留 `1.00 mm`（5 层）封顶**（压纹处仍留 `0.60 mm` = 3 层）。
4. **架空主板（`0.60 mm` 凸点垫高）+ 磁铁周 `2.00 mm` 深排线仓**：4 颗主板垫高凸点升至 **`0.60 mm`**（磁铁原地不动、顶壳内部同步多挖让位），主板在磁铁上方即有 `0.60 mm` 架空隙，排线区总净空达 **`2.60 mm`**，彻底消除红黑排线与黑胶带顶起（槽底仍留 `0.80 mm` = 4 层实心 PLA）。
5. **齐平一体打印防丢 RST 按键（内置 + 独立双方案）**：`lid.stl` 已内置齐平 `rst` 按键（顶面与饼干外表面齐平、防误触），仅靠首层（`0.20 mm` 一层高）两根 `0.46 mm` 细丝与顶壳相连，内部预留 `0.30 mm` 轴孔 / `0.35 mm` 法兰仓 / `0.50 mm` 竖向防粘连大间隙 + `45°` 无悬空法兰——**默认直接打 `lid.stl` 即可**，装机后指甲轻按「咔哒」断丝即变为顺滑防丢活动键；**如需撞色（如白饼干配橙按键）**，直接用水口钳剪断/按出内置按键，换上独立打印的 `rst.stl` 即可。
6. **精准圆角 USB-C 跑道口（`R1.45`）**：严格匹配 XIAO USB-C 金属外壳 `8.94 × 3.21 mm / R1.25` 轮廓并四周等距放宽 `0.20 mm`（`9.34 × 3.61 mm / R1.45`），底壳与顶盖打印方向均无悬空、主板可垂直顺滑落位。
7. **对称鱼骨夹心饼干**：顶盖与衣服背片严格等厚（`3.60 mm`），均采用 52 波连续柔和饼干压边与内凹 0.40 mm 耳石鱼骨印框花纹；中间底壳保持 100% 光滑素面夹心层。推荐**白色打顶盖+衣服背片、橙色打中间底壳**（若想要撞色按键，再单独橙色打印 `rst.stl` 替换即可）。

## 3D 打印建议（PLA / 0.4 mm 喷嘴）

- **层高与首层**：强烈建议统一 **`0.20 mm` 层高**（背片 `0.40 mm` 底皮 = 2 层，所有侧墙波纹行边界、大面 `0.40 mm` 鱼骨与花纹均严格对齐 `0.20 mm` 层高）。
- **打印朝向**：直接沿用 STL 默认朝向，**无需支撑**：
  - `tray.stl`、`clothing_plate.stl`：磁吸接触面朝下紧贴 PEI 板（保证两片滑动面都是顺滑 PEI 质感）。
  - `lid.stl`、`rst.stl`：顶面朝下打印。
- **外墙速度**：建议外墙降到 `50–60 mm/s`、关闭圆弧拟合（Arc Fitting），让全周波纹边缘利落不糊。
- **背片磁铁暂停换料（注意高度已更新！）**：`0.20 mm` 层高下，在 **`Z = 2.60 mm` 层完成后、第一层封顶前暂停**，放入两枚 Ø10 × 2 mm 磁铁并核对极性后再续打。

## 磁铁极性装配

- **推荐「同极推牌模式」**：主壳内两枚磁铁朝滑动面**同极**（如全 N），背片内两枚朝滑动面**全相反极**（全 S）。{flip_desc}
- **拆铁回收提示**：背片底面仅 `0.40 mm`（2 层），回收时逆光可辨磁铁轮廓，用美工刀在底面轻划十字挑开即可完整取出磁铁。
""", encoding="utf8")


def export_variant(out_root, length=27, thickness=5, centres=CENTRES, x_centered=True, version_prefix="v13-biscuit-502025", extra_note=""):
    folder = out_root
    folder.mkdir(parents=True, exist_ok=True)
    version = version_prefix
    print(f"Building {version} (502025 {length}x20x{thickness}, centres={centres}, tray_skin={TRAY_BOTTOM_SKIN}, plate_skin={PLATE_BOTTOM_SKIN} mm)...")
    parts, solids, cell, stats = build_enclosure(length, thickness, centres=centres, x_centered=x_centered, with_textures=True)
    print("  Texture stats:", stats)

    write_docs(folder, length, thickness, centres, x_centered, version_prefix.upper(), extra_note)

    assembly = cq.Assembly(name="Teletine " + version.upper())
    for name, s in parts.items():
        if name == "clothing_plate":
            assembly.add(s.translate((0, W + 6.0, 0)), name=name)
        elif name == "rst":
            assembly.add(s.translate((-10.0, 0, 0)), name="rst_spare_two_tone")
        else:
            assembly.add(s, name=name)
        export_s = s.rotate((0, 0, 0), (1, 0, 0), 180) if name in ("lid", "rst") else s
        p = folder / (name + ".stl")
        export_s.translate((0, 0, -export_s.BoundingBox().zmin)).exportStl(
            str(p), tolerance=0.015, angularTolerance=0.12)
        check_mesh(p)
        print(f"  Exported {p.name} ({p.stat().st_size // 1024} KB)")

    assembly.add(cq.Compound.makeCompound(solids), name="Reference_XIAO")
    assembly.add(cell, name="Battery_502025_envelope")
    assembly.export(str(folder / "assembly.step"))

    zip_path = folder / f"teletine-{version}-print.zip"
    with ZipFile(zip_path, "w", ZIP_DEFLATED) as archive:
        for path in [*(folder / (n + ".stl") for n in parts), folder / "装配说明.md"]:
            archive.write(path, path.name)
    with ZipFile(zip_path) as archive:
        assert set(archive.namelist()) == {"tray.stl", "lid.stl", "rst.stl", "clothing_plate.stl", "装配说明.md"}
        assert archive.testzip() is None
    print(f"  Done -> {zip_path.name}")


if __name__ == "__main__":
    export_variant(OUT, 27, 5, CENTRES, True, "v13-biscuit-502025")
