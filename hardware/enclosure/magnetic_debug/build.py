"""Magnetic Debug 1.1.1. Interchangeable A/B carriers, dummy-cell tests only."""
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
L, W, H = 43.4, 31.0, 10.00
CORNER, ROLL = 5.4, 1.00
TRAY_BOTTOM = 0.20          # assembly datum, exported STL starts at zero
LAYER = 0.20
TRAY_BOTTOM_SKIN = 0.40     # 2 x 0.20 mm solid bottom skin on tray
MAG_START = TRAY_BOTTOM + TRAY_BOTTOM_SKIN   # 0.60 (STL 0.40): bottom of midframe & magnets
MAG_END = MAG_START + 2.00                   # 2.60 (STL 2.40): top of Ø6x2 mm magnets
MIDFRAME_ROOF = 0.40        # 2 x 0.20 mm solid roof printed flat on PEI bed
FLOOR = MAG_END + MIDFRAME_ROOF              # 3.00 (STL 2.80): midframe top flush with FLOOR
RAISE = H - FLOOR - 6.2     # 0.80 -> 5.90 mm battery bay (+0.90 mm headroom above 5.0 mm cell)
LID_H = 3.60
PLATE_H = 3.60
PLATE_BOTTOM_SKIN = 0.40
TRAY_MAG_DIA = 6.10         # user-verified snug fit for Ø6x2 mm N35
PLATE_MAG_DIA = 6.40        # loose A-group clothing plate for crisp click

# Universal rectangular cartridge bay in tray (33.0 x 21.8 mm — huge freedom for A/B & future layouts!)
BAY_X0, BAY_X1 = 6.20, 39.20
BAY_Y0, BAY_Y1 = 5.20, 27.00
BAY_R = 2.00
MF_GAP = 0.15               # easy slip-fit per side (zero binding!)
MF_X0, MF_X1 = BAY_X0 + MF_GAP, BAY_X1 - MF_GAP
MF_Y0, MF_Y1 = BAY_Y0 + MF_GAP, BAY_Y1 - MF_GAP
MF_R = BAY_R - MF_GAP

# Sleek back-edge tray peninsula holding the 4th PCB standoff (clears BOTH A & B rear magnets!)
STANDOFF_4 = (16.95, 21.80)
PEN_X0, PEN_X1 = 16.05, 17.85
PEN_Y0, PEN_Y1 = 20.90, BAY_Y1 + 0.20

# Front wire & black-tape rounded cutout in midframe (hugs front magnets with Ø8.00 mm rings!)
WIRE_CUT_X0, WIRE_CUT_X1 = 12.20, 22.40
WIRE_CUT_Y0, WIRE_CUT_Y1 = MF_Y0 - 0.50, 14.00
WIRE_MAG_KEEP_DIA = 8.00    # 0.95 mm solid ring wall around each Ø6.10 magnet

# Tray stiffening cross-ribs: FULL WALL-TO-WALL + truss with 45-deg self-centering top chamfers!
RIB_H = 1.20                # Z_stl 0.40 -> 1.60 mm (4x stiffer tray floor!)
RIB_W = 1.60
RIB_CHAMFER = 0.45          # 45-deg trapezoidal top chamfer for smooth tilted midframe drop-in
RIB_CLEAR_XY = 0.15         # midframe mating groove +0.15 mm per side
RIB_CLEAR_Z = 0.15          # midframe mating groove +0.15 mm Z clearance
H_RIB_X0, H_RIB_X1 = BAY_X0 - 0.20, BAY_X1 + 0.20   # 100% wall-to-wall continuous beam!
V_RIB_X = 26.60             # 100% wall-to-wall vertical cross-rib between middle & right magnets

# 4-Corner Distributed Hinge-and-Snap (pure single-axis 45-deg tilt-in, extra tight lock!):
# * Left (-X): 2 rigid locating tongues at Y = 10.0 & 21.0 (flanking the full-span H-rib!)
# * Right (+X): 2 cantilevered flex-beam snaps at Y = 10.0 & 21.0 (tight 0.34 mm detent!)
SNAP_YS = (10.00, 21.00)
TONGUE_OUT = 0.85           # protrudes -X from MF_X0 into tray left wall slots
TONGUE_W = 4.60
TONGUE_Z0 = MAG_START + 0.55   # STL 0.95..2.05 mm
TONGUE_Z1 = MAG_START + 1.65

FLEX_SLOT_X0, FLEX_SLOT_X1 = 36.65, 38.05   # 1.40 mm relief slot -> 1.00 mm springy beam at X=38.05..39.05
FLEX_SLOTS_Y = ((6.80, 13.50), (17.50, 24.20))  # 2 separate 6.7 mm beams flanking the H-rib!
SNAP_OUT = 0.34             # tighter 45-deg snap detent on both right flex beams!
SNAP_W = 3.80
SNAP_Z0 = MAG_START + 0.60
SNAP_Z1 = MAG_START + 1.60

PCB_STANDOFF = 1.40         # 7 x 0.20 mm layers
LID_PCB_PLAY = 0.20
RELIEF_DEPTH = FLOOR - (TRAY_BOTTOM + 0.80)  # deep front wire bay stays at Z_stl = 0.80 mm
BAT_LEN, BAT_THICK = 27.0, 5.0
FRONT_LIP_ADD = 0.20        # smooth +0.20 mm front rim thickening

# ============================================================
# OTOLITH SOLID FISHBONE LOGO (200x100 units)
# ============================================================
FISH_T = 14.0
FISH_POLYS = [
    [(0.0, 50.0), (50.0, 0.0), (50.0, 100.0)],
    [(50.0, 43.0), (157.0, 43.0), (157.0, 57.0), (50.0, 57.0)],
    *[[(x, 10.0), (x + FISH_T, 10.0), (x + FISH_T, 90.0), (x, 90.0)]
      for x in (69.75, 100.0, 130.25)],
    [(157.0, 43.0), (200.0, 0.0), (200.0, 100.0), (157.0, 57.0)],
]

BISCUIT_WAVES = 52
BISCUIT_WAVE_AMP = 0.24
BISCUIT_WAVE_EMBED = 0.18
BISCUIT_WAVE_SAMPLES = 8
BISCUIT_BEVEL_Z = 0.28


# ============================================================
# BASIC PRIMITIVES & CHECKS
# ============================================================
def box(x0, x1, y0, y1, z0, z1):
    return cq.Solid.makeBox(x1 - x0, y1 - y0, z1 - z0, cq.Vector(x0, y0, z0))


def disk(x, y, d, z0, z1):
    return cq.Solid.makeCylinder(d / 2.0, z1 - z0, cq.Vector(x, y, z0))


def rrect(x0, x1, y0, y1, z0, z1, r):
    return (cq.Workplane("XY", origin=((x0 + x1) / 2.0, (y0 + y1) / 2.0, z0))
            .rect(x1 - x0, y1 - y0).extrude(z1 - z0)
            .edges("|Z").fillet(r).val())


def perimeter(z0, z1, inset=0.0):
    profile = (cq.Workplane("XY", origin=(L / 2.0, W / 2.0, z0))
               .rect(L - 2 * inset, W - 2 * inset).extrude(z1 - z0)
               .edges("|Z").fillet(CORNER - inset))
    if inset == 0.0:
        if z0 == 0.0:
            profile = profile.edges("<Z").fillet(0.60).edges(">Z").fillet(1.15)
        elif z0 == TRAY_BOTTOM:
            profile = profile.edges("<Z").fillet(ROLL)
        else:
            profile = profile.edges(">Z").fillet(ROLL)
    return profile.val()


def shifted_ring(z0, z1, i, j, front_add=0.0):
    outer = rrect(i, L - i, i - front_add, W - i, z0, z1, CORNER - i)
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


CX, CY = L / 2, W / 2
PITCH = {"A": 9.5, "B": 10.5}


def grid(pitch):
    return tuple((CX + i * pitch, CY + j * pitch / 2) for i in (-1, 0, 1) for j in (-1, 1))


DEPTH = 0.40


def biscuit_border():
    for i in range(16):
        x = CORNER + (L - 2 * CORNER) * i / 15
        for y in (2.6, W - 2.6):
            yield x, y, 90
    for i in range(11):
        y = CORNER + (W - 2 * CORNER) * i / 10
        for x in (2.6, L - 2.6):
            yield x, y, 0
    for sx in (-1, 1):
        for sy in (-1, 1):
            yield (CX + sx * (CX - CORNER + 2.8 / math.sqrt(2)),
                   CY + sy * (CY - CORNER + 2.8 / math.sqrt(2)), 45 * sx * sy)


def biscuit_tools(z, apertures):
    def wp(x, y):
        return cq.Workplane('XY', origin=(x, y, z - DEPTH))
    def slot(x, y, length, width, angle):
        return wp(x, y).slot2D(length, width, angle).extrude(DEPTH + 0.1).val()
    def free(x, y, r):
        return all(math.hypot(x - a, y - b) >= r + rad + 0.58 for a, b, rad in apertures)
    def frame(w, h, r):
        return wp(CX, CY).rect(w, h).extrude(DEPTH + 0.1).edges('|Z').fillet(r).val()
    fish, _ = build_fish_solid(CX, CY, 18.8, z - DEPTH, z + 0.10)
    seal = frame(26.6, 14.4, 5.4).cut(frame(24.8, 12.6, 4.5))
    assert fish.distance(seal) > 1.1
    cuts = [fish, seal]
    for x, y, a in biscuit_border():
        if free(x, y, 0.84):
            cuts.append(slot(x, y, 1.68, 0.86, a))
    def flower(x, y):
        petals = []
        for a in (45, 135, 225, 315):
            t = math.radians(a)
            px, py = x + 1.42 * math.cos(t), y + 1.42 * math.sin(t)
            if not free(px, py, 0.88):
                return
            petals.append(slot(px, py, 1.58, 1.00, a))
        cuts.extend(petals)
    def diamond(x, y):
        if free(x, y, 1.16):
            cuts.append(wp(x, y).rect(1.62, 1.62).extrude(DEPTH + 0.1)
                        .edges('|Z').fillet(0.32).val().rotate((x, y, 0), (x, y, 1), 45))
    for y in (5.86, W - 5.86):
        for x in (6.20, 11.6, CX, L - 11.6, L - 6.20):
            flower(x, y)
        for x in (16.94, L - 16.94):
            diamond(x, y)
    for x in (5.96, L - 5.96):
        flower(x, CY)
        for y in (10.65, W - 10.65):
            diamond(x, y)
    for c in cuts[2:]:
        assert c.distance(seal) > 0.58, c.Center()
    return cuts


def plate_tools(z):
    def wp(x, y):
        return cq.Workplane("XY", origin=(x, y, z - DEPTH))
    def frame(w, h, r):
        return wp(CX, CY).rect(w, h).extrude(DEPTH + 0.1).edges("|Z").fillet(r).val()
    fish, _ = build_fish_solid(CX, CY, 20.0, z - DEPTH, z + 0.10)
    fish = cq.Workplane(obj=fish).edges("|Z").fillet(0.32).val()
    cuts = [fish, frame(28.4, 16.0, 5.4).cut(frame(26, 13.6, 4.2))]
    for y in (3.85, W - 3.85):
        for i in range(-4, 5):
            x = CX + i * 3.9
            if i % 2:
                cuts.append(wp(x, y).slot2D(3.2, 1.4, 90).extrude(DEPTH + 0.1).val())
            else:
                cuts.append(disk(x, y, 1.9, z - DEPTH, z + 0.1))
    for x in (3.85, L - 3.85):
        for i in range(-2, 3):
            y = CY + i * 3.9
            if i % 2:
                cuts.append(disk(x, y, 1.9, z - DEPTH, z + 0.1))
            else:
                cuts.append(wp(x, y).slot2D(3.2, 1.4, 0).extrude(DEPTH + 0.1).val())
    return cuts


def decorate_lid(lid, solids, lid_h):
    a, b, r = [solids[i].BoundingBox().center for i in (55, 59, 25)]
    mx = (a.x + b.x) / 2
    my = solids[77].BoundingBox().center.y
    dy = abs(a.y - b.y) / 2
    apertures = [(a.x, a.y, 0.885), (b.x, b.y, 0.885), (mx, my - dy, 0.885), (mx, my + dy, 0.885), (r.x, r.y, 1.69)]
    punches = biscuit_tools(lid_h, apertures)
    tool = cq.Compound.makeCompound(punches)
    result = lid.cut(tool).clean()
    assert abs(lid.Volume() - result.Volume() - tool.Volume() * DEPTH / (DEPTH + 0.10)) < 0.001
    return result, len(punches)


# ============================================================
# SCALLOPED BISCUIT RIM
# ============================================================
def rounded_rect_perimeter_segments():
    r = CORNER
    sx = L - 2 * r
    sy = W - 2 * r
    arc = 0.5 * math.pi * r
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
    s = s_val % total_len
    for seg in segs:
        length = seg[-1]
        if s <= length + 1e-9:
            u = max(0.0, min(length, s))
            if seg[0] == "line":
                _, (x0, y0), (x1, y1), (nx, ny), ln = seg
                t = u / ln
                return x0 + t * (x1 - x0), y0 + t * (y1 - y0), (x1 - x0) / ln, (y1 - y0) / ln, nx, ny
            _, (cx, cy), r, a0, a1, ln = seg
            ang = a0 + (u / ln) * (a1 - a0)
            nx, ny = math.cos(ang), math.sin(ang)
            return cx + r * nx, cy + r * ny, -math.sin(ang), math.cos(ang), nx, ny
        s -= length
    return eval_perimeter(0.0, segs, total_len)


def apply_biscuit_scallop_edge(shape, z0, z1, flat_x_windows=()):
    segs = rounded_rect_perimeter_segments()
    total_len = sum(seg[-1] for seg in segs)
    n_pts = BISCUIT_WAVES * BISCUIT_WAVE_SAMPLES

    def ring_pts(amp_scale):
        pts = []
        for k in range(n_pts):
            s = (k / n_pts) * total_len
            cx, cy, _, _, nx, ny = eval_perimeter(s, segs, total_len)
            w = 0.5 - 0.5 * math.cos(2.0 * math.pi * BISCUIT_WAVES * (k / n_pts))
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
    z_a, z_b = z0 + bevel, z1 - bevel
    outer_flush = ring_pts(0.0)
    outer_wave = ring_pts(1.0)
    inner = inner_pts()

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
# MODULAR RECTANGULAR MIDFRAME CARTRIDGE (A OR B)
# ============================================================
def left_tongues(pocket=False):
    """2 distributed locating tongues on left (-X) edge (flanking the full-span H-rib)."""
    g = 0.12 if pocket else 0.0
    out = TONGUE_OUT + (0.20 if pocket else 0.0)
    w = TONGUE_W + 2 * g
    z0, z1 = TONGUE_Z0 - g, TONGUE_Z1 + g
    bevel = 0.28  # generous 45-deg pivot bevel for smooth 45-deg tilted insertion!
    pts = [(-0.25, z0), (0.0, z0), (out, z0 + bevel), (out, z1 - bevel), (0.0, z1), (-0.25, z1)]
    solids = [
        cq.Workplane("XZ", origin=(0, sy, 0))
        .polyline([(MF_X0 - u, z) for u, z in pts]).close()
        .extrude(w / 2.0, both=True).val()
        for sy in SNAP_YS
    ]
    return solids[0].fuse(solids[1]).clean()


def right_snap_detents(pocket=False):
    """2 distributed tight 45-deg snap detents on the right (+X) cantilevered flex beams."""
    g = 0.08 if pocket else 0.0
    out = SNAP_OUT + (0.10 if pocket else 0.0)
    w = SNAP_W + 2 * g
    z0, z1 = SNAP_Z0 - g, SNAP_Z1 + g
    ramp = out + 0.06
    pts = [(-0.25, z0), (0.0, z0), (out, z0 + ramp), (out, z1 - ramp), (0.0, z1), (-0.25, z1)]
    solids = [
        cq.Workplane("XZ", origin=(0, sy, 0))
        .polyline([(MF_X1 + u, z) for u, z in pts]).close()
        .extrude(w / 2.0, both=True).val()
        for sy in SNAP_YS
    ]
    return solids[0].fuse(solids[1]).clean()


def tray_cross_ribs(clearance_xy=0.0, clearance_z=0.0):
    """Full wall-to-wall + stiffening ribs with 45-deg trapezoidal top lead-in chamfers
    so a 45-deg tilted midframe glides smoothly onto the ribs without catching."""
    z0 = MAG_START - (0.10 if clearance_z > 0 else 0.04)
    z1 = MAG_START + RIB_H + clearance_z
    half_bot = RIB_W / 2.0 + clearance_xy
    # Extra bottom lead-in flare on the midframe groove so tilted entry self-centers!
    if clearance_xy > 0:
        flare = 0.35
        h_pts = [
            (CY - half_bot - flare, z0), (CY - half_bot, z0 + flare),
            (CY - half_bot, z1 - RIB_CHAMFER), (CY - half_bot + RIB_CHAMFER, z1),
            (CY + half_bot - RIB_CHAMFER, z1), (CY + half_bot, z1 - RIB_CHAMFER),
            (CY + half_bot, z0 + flare), (CY + half_bot + flare, z0),
        ]
        v_pts = [
            (V_RIB_X - half_bot - flare, z0), (V_RIB_X - half_bot, z0 + flare),
            (V_RIB_X - half_bot, z1 - RIB_CHAMFER), (V_RIB_X - half_bot + RIB_CHAMFER, z1),
            (V_RIB_X + half_bot - RIB_CHAMFER, z1), (V_RIB_X + half_bot, z1 - RIB_CHAMFER),
            (V_RIB_X + half_bot, z0 + flare), (V_RIB_X + half_bot + flare, z0),
        ]
    else:
        h_pts = [
            (CY - half_bot, z0), (CY - half_bot, z1 - RIB_CHAMFER),
            (CY - half_bot + RIB_CHAMFER, z1), (CY + half_bot - RIB_CHAMFER, z1),
            (CY + half_bot, z1 - RIB_CHAMFER), (CY + half_bot, z0),
        ]
        v_pts = [
            (V_RIB_X - half_bot, z0), (V_RIB_X - half_bot, z1 - RIB_CHAMFER),
            (V_RIB_X - half_bot + RIB_CHAMFER, z1), (V_RIB_X + half_bot - RIB_CHAMFER, z1),
            (V_RIB_X + half_bot, z1 - RIB_CHAMFER), (V_RIB_X + half_bot, z0),
        ]
    h_rib = (cq.Workplane("YZ", origin=(H_RIB_X0 - clearance_xy, 0, 0))
             .polyline(h_pts).close().extrude((H_RIB_X1 + clearance_xy) - (H_RIB_X0 - clearance_xy)).val())
    v_rib = (cq.Workplane("XZ", origin=(0, BAY_Y0 - 0.20, 0))
             .polyline(v_pts).close().extrude(-(BAY_Y1 + 0.20 - (BAY_Y0 - 0.20))).val())
    return h_rib.fuse(v_rib).clean()


def build_midframe(centres):
    """Universal-footprint rectangular 2.40 mm solid magnet cartridge.
    Prints upside-down: 0.40 mm flat roof on PEI bed, zero protrusions, zero supports."""
    mf = rrect(MF_X0, MF_X1, MF_Y0, MF_Y1, MAG_START, FLOOR, MF_R)

    # 0.50 mm 45-deg bottom-right entry bevel on MF_X1 so rotating the right side down at 45-deg
    # clears the right tray wall effortlessly before the 2 tight snaps click in!
    bevel_cut = (cq.Workplane("XZ", origin=(0, MF_Y0 - 0.50, 0))
                 .polyline([(MF_X1 - 0.50, MAG_START - 0.10), (MF_X1 + 0.20, MAG_START - 0.10),
                            (MF_X1 + 0.20, MAG_START + 0.50)])
                 .close().extrude(-(MF_Y1 - MF_Y0 + 1.00)).val())
    mf = mf.cut(bevel_cut)

    # Back-edge U-notch clearing the tray's 4th PCB standoff peninsula
    mf = mf.cut(rrect(PEN_X0 - MF_GAP, PEN_X1 + MF_GAP, PEN_Y0 - MF_GAP, MF_Y1 + 0.50,
                      MAG_START - 0.10, FLOOR + 0.10, 0.40))

    # Expanded front wire & black-tape cutout, smoothly hugging front magnets with Ø8.00 mm rings!
    wire_cut = rrect(WIRE_CUT_X0, WIRE_CUT_X1, WIRE_CUT_Y0, WIRE_CUT_Y1,
                     MAG_START - 0.10, FLOOR + 0.10, 1.50)
    for mx, my in centres:
        wire_cut = wire_cut.cut(disk(mx, my, WIRE_MAG_KEEP_DIA, MAG_START - 0.20, FLOOR + 0.20))
    mf = mf.cut(wire_cut)

    # 2 separate right cantilevered flex-beam relief slots (flanking the full-span H-rib!)
    for y0, y1 in FLEX_SLOTS_Y:
        mf = mf.cut(rrect(FLEX_SLOT_X0, FLEX_SLOT_X1, y0, y1, MAG_START - 0.10, FLOOR + 0.10, 0.50))

    # Fuse 2 distributed left tongues + 2 distributed right tight snaps
    mf = mf.fuse(left_tongues(pocket=False), right_snap_detents(pocket=False))

    # Cut self-centering chamfered mating grooves on underside for the full-span tray + ribs
    mf = mf.cut(tray_cross_ribs(clearance_xy=RIB_CLEAR_XY, clearance_z=RIB_CLEAR_Z))

    # Cut the 6 Ø6.10 x 2.00 mm magnet pockets from the underside (leaves 0.40 mm smooth solid roof!)
    for mx, my in centres:
        mf = mf.cut(disk(mx, my, TRAY_MAG_DIA, MAG_START - 0.10, MAG_END))

    mf = mf.clean()
    assert mf.isValid() and len(mf.Solids()) == 1
    return mf


# ============================================================
# CORE ENCLOSURE BUILDER
# ============================================================
def build_enclosure():
    length_gain = BAT_LEN - 25
    thickness_gain = BAT_THICK - 5
    lid_h = H + thickness_gain

    source = cq.importers.importStep(str(REF)).val()
    solids = [place_xiao(s) for s in source.Solids()]
    offset = (FLOOR + PCB_STANDOFF) - solids[60].BoundingBox().zmin
    solids = [s.translate((0, 0, offset)) for s in solids]

    pcb, usb, shield, switch = solids[60], solids[18], solids[24], solids[25]
    b = pcb.BoundingBox()
    assert abs(b.xlen - 17.78) < 0.01 and abs(b.ylen - 20.955) < 0.01
    assert abs(b.zmin - (FLOOR + PCB_STANDOFF)) < 1e-4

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
    lid = perimeter(seam, lid_h).cut(shifted_ring(seam - 0.10, seam + 1.53, 1.18, 2.73, FRONT_LIP_ADD))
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

    # Clear the unused solid block behind the PCB (X in [5.80, 21.10], Y in [22.87, 28.40])
    # down to FLOOR so the entire universal midframe bay is 100% open from above (zero overhang!).
    # Keeps a small rear PCB stop-shoulder on the left edge (X < 5.80) outside the bay.
    tray = tray.cut(box(5.80, 21.10, b.ymax + 0.18, W - 2.60, FLOOR, seam + 2.15))

    # Deep front wire relief corridor:
    # * Extended in +X to X = 36.50 (trims back the bulky battery-side front-right block)
    # * Extended in +Y to Y = 6.20 so its Z-fillets sit inside the bay -> crisp, straight edges at Y = 5.20 (zero sharp cusps!)
    front_wire = (cq.Workplane("XY", origin=((10.4 + 36.5) / 2.0, 4.10, FLOOR - RELIEF_DEPTH))
                  .rect(36.5 - 10.4, 4.20).extrude(RELIEF_DEPTH + 0.02)
                  .edges("|Z").fillet(0.80).edges("<Z").fillet(0.18).val())
    tray = tray.cut(front_wire).clean()

    # Carve ONE clean universal rectangular bay (Z_stl: 0.40 -> 2.80) leaving the back-edge standoff peninsula!
    bay = rrect(BAY_X0, BAY_X1, BAY_Y0, BAY_Y1, MAG_START, FLOOR + 0.05, BAY_R)
    peninsula = rrect(PEN_X0, PEN_X1, PEN_Y0, PEN_Y1, MAG_START - 0.10, FLOOR + 0.10, 0.30)
    tray = tray.cut(bay.cut(peninsula)).clean()

    # Fuse the + stiffening cross-ribs directly onto the 0.40 mm tray floor (4x stiffer!)
    tray = tray.fuse(tray_cross_ribs()).clean()

    # Cut the 2 distributed left tongue slots + 2 distributed right snap pockets
    tray = tray.cut(left_tongues(pocket=True), right_snap_detents(pocket=True)).clean()

    # 4 PCB standoffs — ALL solidly on tray floor (3 outside bay + 1 on the back-edge peninsula)
    standoff_pts = [
        (3.80, 4.50),
        (8.80, 3.30),
        (3.80, 20.60),
        STANDOFF_4,
    ]
    for sx, sy in standoff_pts:
        assert tray.isInside((sx, sy, FLOOR - 0.05)), f"Standoff ({sx},{sy}) not on solid tray floor"
        tray = tray.fuse(box(sx - 0.60, sx + 0.60, sy - 0.65, sy + 0.65, FLOOR - 0.04, b.zmin))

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

    # Build BOTH swappable cartridges (B = 10.5 mm primary, A = 9.5 mm optional swap!)
    midframe_B = build_midframe(grid(PITCH["B"]))
    midframe_A = build_midframe(grid(PITCH["A"]))

    # Clothing plate A_loose (9.5 mm pitch, Ø6.40 loose pockets, top 0.80 mm)
    plate = perimeter(0.0, PLATE_H)
    for mx, my in grid(PITCH["A"]):
        plate = plate.cut(disk(mx, my, PLATE_MAG_DIA, PLATE_BOTTOM_SKIN, 2.80))
    plate = plate.cut(cq.Compound.makeCompound(plate_tools(PLATE_H))).clean()
    plate, _ = apply_biscuit_scallop_edge(plate, z0=0.85, z1=PLATE_H - 1.17)

    # Decorate lid & add scalloped biscuit rim
    lid, _ = decorate_lid(lid, solids, lid_h)
    usb_flat = [(port_bounds.xmin - 0.65, port_bounds.xmax + 0.65, 1.5)]
    lid, _ = apply_biscuit_scallop_edge(lid, z0=seam + 0.15, z1=lid_h - ROLL - 0.08, flat_x_windows=usb_flat)
    lid = lid.cut(port).clean()

    tray = tray.clean()
    lid_shell = lid
    lid_integrated = lid_shell.fuse(key, rst_tabs).clean()
    parts = dict(
        tray=tray,
        midframe_B=midframe_B,
        midframe_A=midframe_A,
        lid=lid_integrated,
        clothing_plate_A_loose=plate,
    )

    # ============================================================
    # AUTOMATED GEOMETRIC VERIFICATION
    # ============================================================
    for name, s in parts.items():
        assert s.isValid() and len(s.Solids()) == 1, f"{name} invalid or multi-solid ({len(s.Solids())})"
    clear(lid_integrated, tray, "lid vs tray joint")
    for label, mf, centres in (("B", midframe_B, grid(PITCH["B"])), ("A", midframe_A, grid(PITCH["A"]))):
        clear(mf, tray, f"midframe_{label} seated inside universal tray")
        clear(mf, cell, f"midframe_{label} vs battery")
        for i, comp in enumerate(solids):
            clear(mf, comp, f"midframe_{label} vs XIAO solid {i}")
        # Verify both left tongue and right snap engage solidly on upward lift (+0.40 mm)
        engage = mf.translate((0, 0, 0.40)).intersect(tray).Volume()
        assert engage > 1.0, f"midframe_{label} retention too weak ({engage:.3f})"
        # Verify all 6 magnets fit cleanly & roof + tray bottom skin are intact
        for mx, my in centres:
            mag_dummy = disk(mx, my, 6.00, MAG_START, MAG_END)
            clear(tray, mag_dummy, f"tray vs {label} magnet ({mx},{my})")
            clear(mf, mag_dummy, f"midframe_{label} vs magnet ({mx},{my})")
            assert mf.isInside((mx, my, MAG_END + 0.20)), f"midframe_{label} roof missing at ({mx},{my})"
            cap = disk(mx, my, TRAY_MAG_DIA, TRAY_BOTTOM, MAG_START)
            assert cap.cut(tray).Volume() < 1e-6, f"broken bottom skin at ({mx},{my})"
        # Verify front wire crossing slot (X=16.9, Y=4..12) is open
        for py in (4.0, 8.0, 12.0):
            assert not mf.isInside((16.90, py, MAG_START + 0.50)), f"midframe_{label} blocks wire at y={py}"
        # Verify unobstructed top-down drop-in (body minus left tongue & right/front-right snap tips clears tray at all dz > 0!)
        mf_body_only = mf.intersect(box(MF_X0, MF_X1, MF_Y0, MF_Y1, 0, H))
        for dz in (0.5, 1.5, 3.0, 5.0):
            clear(mf_body_only.translate((0, 0, dz)), tray, f"midframe_{label} top-down drop-in dz={dz}")
        print(f"midframe_{label}: verified OK, lift retention={engage:.2f} mm3")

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
    return parts, standoff_pts


def export_stl(s, path, flip=False):
    s = s.rotate((0, 0, 0), (1, 0, 0), 180) if flip else s
    s.translate((0, 0, -s.BoundingBox().zmin)).exportStl(str(path), tolerance=0.015, angularTolerance=0.12)
    check_mesh(path)


if __name__ == "__main__":
    parts, standoffs = build_enclosure()
    print("PCB standoffs:", standoffs)
    print(f"Height: base={FLOOR-TRAY_BOTTOM:.2f} mm, body={H-TRAY_BOTTOM:.2f} mm, combined={H-TRAY_BOTTOM+PLATE_H:.2f} mm")
    for name, part in parts.items():
        flip = name in ("lid", "midframe_B", "midframe_A")
        path = OUT / f"{name}.stl"
        export_stl(part, path, flip=flip)
        print(f"{path.name}: {part.Volume()/1000:.3f} cm3 (flip={flip})")

    for choice in ("A","B"):
        asm=cq.Assembly(name="MagneticDebug_"+choice)
        for name in ("tray","lid","midframe_"+choice):
            asm.add(parts[name].translate((0,0,-TRAY_BOTTOM)),name=name)
        asm.export(str(OUT/f"debug_{choice}.step"))
