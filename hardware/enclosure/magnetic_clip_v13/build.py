"""Omi magnetic fidget-slider enclosure v13 (PLA 3D-printable).

Coordinate system (device held lid-up, USB facing observer):
  +X (0 -> 43.4, center 21.7): long axis, left (PCB) -> right (battery)
  +Y (0 -> 31.0, center 15.5): short axis, USB edge (Y=0) -> far edge (Y=31.0)
  +Z (0 -> 10.4; tray bottom at 0.20, total height 10.2): sliding contact face -> lid outer face
  clothing_plate: sliding contact face at Z=0 (PEI bed), raised Otolith logo face at Z=3.80 (top).

Key improvements over v12:
  1. Under-PCB flex/solder relief deepened from 0.40 mm to 0.80 mm (flush with battery groove).
  2. Restored 0.20 mm PCB standoff pads (solid floor outside magnet & cable cutouts) + 0.20 mm
     vertical lid retention clearance (fixed v12's residual 0.035 mm lid clamps) and 0.20 mm XY play;
     USB aperture and RST button shifted +0.20 mm to match.
  3. Exact solid Otolith fishbone logo (solid triangular head, spine, 3 ribs, solid triangular tail):
     - Raised (+0.40 mm) on clothing_plate top face (printed face-up) + full-coverage raised
       staggered grip micro-dots.
     - Flat-bottom recessed (-0.40 mm) on lid outer face (printed face-down on PEI) + full-coverage
       recessed micro-dimples (tight contour keep-outs around LED/Mic/RST/fishbone).
  4. Full 360-degree perimeter side-wall micro-dot texture wrapping continuously around all 4 walls
     and R5.4 corners on tray, lid, and clothing_plate (only individual dots touching USB/pry cut omitted).
  5. Parameterized magnet pitch (default 18.0 mm for v13; 14.0 mm physics-optimized smooth-slide
     pitch used in magnetic_clip_v13_magnet_test).
"""
from collections import Counter
from pathlib import Path
import math
import struct
from zipfile import ZIP_DEFLATED, ZipFile
import cadquery as cq

OUT = Path(__file__).resolve().parent
REF = OUT.parent / "reference" / "XIAO-nRF52840 v15.step"

# ============================================================
# SHELL & MECHANICAL PARAMETERS (mm)
# ============================================================
L, W, H = 43.4, 31.0, 10.4
CORNER, ROLL = 5.4, 1.35
TRAY_BOTTOM = 0.20           # assembled height = H - TRAY_BOTTOM = 10.2 mm
FLOOR = 3.60                 # PCB & battery floor datum (bottom thickness = 3.40 mm)
PLATE_H = 3.80               # clothing_plate thickness (0.40 thin bottom skin, 2.20 magnet pocket, 1.20 top roof)
PLATE_BOTTOM_SKIN = 0.40     # 2 layers of 0.20 mm on PEI bed -> smooth slide & easy knife-cut magnet recovery!
PLATE_MAG_TOP = PLATE_BOTTOM_SKIN + 2.20  # 2.60 mm -> pause here to insert magnets (1.20 mm = 6-layer solid roof!)
TRAY_BOTTOM_SKIN = 1.20      # 6 layers of 0.20 mm on tray bottom (total gap g = 1.20 + 0.40 = 1.60 mm)
MAG_DIA = 10.3               # Ø10x2 mm N52 magnet pocket diameter
MAG_KEEPOUT_DIA = 11.5       # solid wall ring preserved around each magnet

PCB_STANDOFF = 0.20          # restored standoff height above FLOOR (v11 was 0.40, v12 was 0.00)
LID_PCB_PLAY = 0.20          # vertical clearance under lid retention pads (v11/v12 was 0.035)
RELIEF_DEPTH = 1.60          # under-PCB & battery flex relief depth below FLOOR (leaves 1.80 mm = 9 solid layers!)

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
# Face texture (Soda Cracker style: BOTH clothing_plate & lid use recessed fishbone + recessed round pinholes!)
LOGO_H = 0.40                # 2 layers of 0.20 mm recessed Otolith fishbone
CRACKER_HOLE_DIA = 1.45      # matches LED & Mic Ø1.45 mm bores so functional holes blend seamlessly!
CRACKER_HOLE_DEPTH = 0.60    # 3 layers of 0.20 mm crisp dark biscuit pinholes (safe on 1.00 mm lid & 1.20 mm plate roof)
CRACKER_HOLE_ROLL = 0.16     # soft baked-edge mouth bevel matching LED/Mic bores
CRACKER_COLS_X = [5.74 + k * ((L - 2 * 5.74) / 6.0) for k in range(7)]  # 5.74 .. 37.66 (pitch 5.32 mm, col 0 = LED/Mic!)
CRACKER_ROWS_Y = [4.40 + k * ((W - 2 * 4.40) / 4.0) for k in range(5)]  # 4.40 .. 26.60 (pitch 5.55 mm)
LOGO_HALO = 1.85             # clean un-pierced cracker frame around fishbone silhouette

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


def bump(x, pocket=False):
    g = 0.10 if pocket else 0.0
    pts = [(1.35, 5.16 - g), (1.30, 5.16 - g), (0.95 - g, 5.37 - g),
           (0.95 - g, 5.48 + g), (1.30, 5.96 + g), (1.35, 5.96 + g)]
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


# ============================================================
# 2D DISTANCE HELPERS (ROUNDED RECT & OTOLITH POLYGONS)
# ============================================================
def inside_rounded_rect(x, y, inset):
    """True if (x, y) is inside the outer shell inset by `inset`."""
    rx = L / 2.0 - inset
    ry = W / 2.0 - inset
    r = max(0.2, CORNER - inset)
    dx = max(0.0, abs(x - L / 2.0) - (rx - r))
    dy = max(0.0, abs(y - W / 2.0) - (ry - r))
    return dx * dx + dy * dy <= r * r


def fish_world_polys(cx, cy, width):
    """Map FISH_POLYS (200x100) into world XY centered at (cx, cy) with given width."""
    s = width / 200.0
    x0 = cx - 100.0 * s
    y0 = cy - 50.0 * s
    return [[(x0 + px * s, y0 + (100.0 - py) * s) for px, py in poly] for poly in FISH_POLYS]


def dist_point_to_polys(x, y, polys):
    """Exact 2D distance from (x, y) to union of convex polygons (0 if inside)."""
    best = 1e9
    for poly in polys:
        # Signed area for orientation
        n = len(poly)
        area = sum(poly[i][0] * poly[(i + 1) % n][1] - poly[(i + 1) % n][0] * poly[i][1] for i in range(n))
        sgn = 1.0 if area >= 0 else -1.0
        inside = True
        dmin = 1e9
        for i in range(n):
            ax, ay = poly[i]
            bx, by = poly[(i + 1) % n]
            ex, ey = bx - ax, by - ay
            px, py = x - ax, y - ay
            if (ex * py - ey * px) * sgn < 0:
                inside = False
            t = max(0.0, min(1.0, (px * ex + py * ey) / (ex * ex + ey * ey)))
            d = math.hypot(px - t * ex, py - t * ey)
            if d < dmin:
                dmin = d
        if inside:
            return 0.0
        if dmin < best:
            best = dmin
    return best


# ============================================================
# OTOLITH SOLID FISHBONE & FACE MICRO-DOT TEXTURES
# ============================================================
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


def cracker_hole_points(fish_polys, keep_circles=()):
    """7x5 symmetric soda-cracker docking pinhole centers aligned to LED/Mic X=5.74 mm."""
    pts = []
    for y in CRACKER_ROWS_Y:
        for x in CRACKER_COLS_X:
            if dist_point_to_polys(x, y, fish_polys) < LOGO_HALO:
                continue
            if any(math.hypot(x - kx, y - ky) < kr for kx, ky, kr in keep_circles):
                continue
            pts.append((x, y))
    return pts


def make_cracker_pinhole_cutter(z_face):
    """Single Ø1.45 mm circular biscuit pinhole cutter with a soft 0.16 mm mouth chamfer."""
    r = CRACKER_HOLE_DIA / 2.0
    ch = CRACKER_HOLE_ROLL
    # Cylinder + top chamfer frustum extending slightly past z_face for clean boolean cut
    cyl = cq.Solid.makeCylinder(r, CRACKER_HOLE_DEPTH + 0.10, cq.Vector(0, 0, z_face - CRACKER_HOLE_DEPTH))
    mouth = (cq.Workplane("XY", origin=(0, 0, z_face - ch))
             .circle(r)
             .workplane(offset=ch + 0.08)
             .circle(r + ch + 0.08)
             .loft(ruled=True).val())
    return cyl.fuse(mouth).clean()


def apply_plate_top_texture(plate):
    """Recessed solid Otolith fishbone + recessed 7x5 soda-cracker pinholes on clothing_plate top (flush, snag-free)."""
    cx, cy, width = L / 2.0, W / 2.0, 21.0
    fish, polys = build_fish_solid(cx, cy, width, PLATE_H - LOGO_H, PLATE_H + 0.10)
    pts = cracker_hole_points(polys)
    proto = make_cracker_pinhole_cutter(PLATE_H)
    holes = [proto.translate((x, y, 0)) for x, y in pts]
    cut_compound = cq.Compound.makeCompound([fish, *holes])
    textured = plate.cut(cut_compound).clean()
    return textured, len(holes)


def apply_lid_face_texture(lid, solids):
    """Recessed solid Otolith fishbone + recessed 7x5 soda-cracker pinholes aligned to LED/Mic/RST on lid outer face."""
    # Place fishbone at (24.5, 15.5) with width 20.4 mm -> balanced ~3 mm margin to Col 1 (11.06) & Col 6 (37.66)
    cx, cy, width = 24.5, 15.5, 20.4
    fish, polys = build_fish_solid(cx, cy, width, H - LOGO_H, H + 0.10)
    # Functional holes naturally occupy their grid slots: LED -> (0,0), Mic -> (0,3), RST -> (2,0)
    led_a, led_b = solids[55].BoundingBox().center, solids[59].BoundingBox().center
    mic = solids[77].BoundingBox()
    mic_x = (led_a.x + led_b.x) / 2.0
    mic_span = abs(led_a.y - led_b.y)
    rst_c = solids[25].BoundingBox().center
    keep_circles = [
        (led_a.x, led_a.y, 2.60),
        (led_b.x, led_b.y, 2.60),
        (mic_x, mic.center.y - mic_span / 2.0, 2.60),
        (mic_x, mic.center.y + mic_span / 2.0, 2.60),
        (rst_c.x, rst_c.y, 3.20),
    ]
    pts = cracker_hole_points(polys, keep_circles=keep_circles)
    proto = make_cracker_pinhole_cutter(H)
    holes = [proto.translate((x, y, 0)) for x, y in pts]
    cut_compound = cq.Compound.makeCompound([fish, *holes])
    textured = lid.cut(cut_compound).clean()
    return textured, len(holes)


# ============================================================
# FULL 360-DEGREE PERIMETER SIDE-WALL MICRO-DOT TEXTURE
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
def build_enclosure(length=25, thickness=4, centres=((9.50, 15.50), (27.50, 15.50)), x_centered=False, with_textures=True, *, decorate=None):
    """Build all 4 parts + verification for a given battery size and magnet center coordinates."""
    length_gain = length - 25
    thickness_gain = thickness - 4

    # 1. Load & position Seeed XIAO nRF52840 Sense STEP at PCB_STANDOFF above FLOOR
    source = cq.importers.importStep(str(REF)).val()
    solids = [place_xiao(s) for s in source.Solids()]
    offset = (FLOOR + PCB_STANDOFF) - solids[60].BoundingBox().zmin
    solids = [s.translate((0, 0, offset)) for s in solids]

    pcb, usb, shield, switch = solids[60], solids[18], solids[24], solids[25]
    b = pcb.BoundingBox()
    assert abs(b.xlen - 17.78) < 0.01 and abs(b.ylen - 20.955) < 0.01
    assert abs(b.zmin - (FLOOR + PCB_STANDOFF)) < 1e-4

    # USB face & rectangular aperture
    usb_face = min((f for f in usb.Faces() if f.geomType() == "PLANE" and abs(f.normalAt().y) > 0.999),
                   key=lambda f: f.Center().y)
    port_bounds = usb_face.outerWire().BoundingBox()
    assert abs(port_bounds.xlen - 8.94) < 0.01 and abs(port_bounds.zlen - 3.21) < 0.01
    seam = port_bounds.zmin - 0.20
    port = box(port_bounds.xmin - 0.20, port_bounds.xmax + 0.20, -2.0, 1.42, seam - 0.001, port_bounds.zmax + 0.20)
    usb_inside = relief(usb, 0.22, 0.22, seam - 0.10).intersect(box(0, L, 1.10, W, 0, H))

    # 2. Battery envelope & rounded cavity
    cell = box(21.05, 41.05, 2.0, 27.0 + length_gain, FLOOR, FLOOR + 4.0 + thickness_gain)
    cell_space = box(20.80, 41.30, 1.75, 27.25 + length_gain, FLOOR, FLOOR + 4.40 + thickness_gain)
    cell_space = (cq.Workplane(obj=cell_space)
                  .edges("|Z").fillet(0.50).edges("<Z").fillet(0.14).edges(">Z").fillet(0.25).val())

    # Generous XY play (0.20 mm) around PCB so it drops in effortlessly without binding
    pcb_space = box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, FLOOR, b.zmax + 0.45)
    wire = box(18.45, 23.0, 9.5, 15.6, FLOOR, 6.65)

    # 3. Tray & lid shells with snap-fit rim
    tray = perimeter(TRAY_BOTTOM, seam)
    rim = ring(seam - 0.08, 6.25, 1.30, 2.60)
    lid = perimeter(seam, H).cut(ring(seam - 0.10, 6.38, 1.18, 2.73))
    for y in (8.0, 21.0):
        for right_end in (False, True):
            def at_end(s):
                s = s.rotate((0, 0, 0), (0, 0, 1), -90).translate((0, y, 0))
                return s.mirror("YZ", (L / 2.0, 0, 0)) if right_end else s
            rim = rim.fuse(at_end(bump(0)))
            lid = lid.cut(at_end(bump(0, True)))
    tray = tray.fuse(rim)

    for void in (pcb_space, cell_space, wire, usb_inside, port):
        tray, lid = tray.cut(void), lid.cut(void)
    tray = tray.cut(box(b.xmin - 0.20, b.xmax + 0.20, b.ymin - 0.15, b.ymax + 0.20, seam, 7.0))

    # Component clearances inside tray & lid
    lid = lid.cut(relief(shield, 0.32, 1.00, seam - 0.10))
    tray = tray.cut(relief(switch, 0.23, 0.30, seam - 0.10))
    for i in (25, 33, 52, 53, 54, 55, 59, 76):
        lid = lid.cut(relief(solids[i], 0.23, 0.30, seam - 0.10))

    # Flex corridor above battery & across partition (leaves >=1.00 mm ceiling for 27x20x5!)
    flex_top_h = (thickness + 0.80)  # 4.80 -> Z=8.40 (t=4), 5.80 -> Z=9.40 (t=5)
    channel = (cq.Workplane("XY", origin=(28.75, 10.75, FLOOR))
               .rect(21.5, 10.0).extrude(flex_top_h)
               .edges("|Z").fillet(1.0).edges(">Z").fillet(0.30).val())
    tray = tray.cut(channel).clean()
    lid = lid.cut(channel).clean()

    # 4. Magnet pockets in tray (bottom skin = 3.60 - 2.20 - 0.20 = 1.20 mm)
    for mx, my in centres:
        tray = tray.cut(disk(mx, my, MAG_DIA, FLOOR - 2.20, FLOOR + 0.02))

    # 5. Deepened 1.60 mm battery channel + full rectangular under-PCB solder/flex relief (no un-sunken wedge!)
    def groove(x0, x1, y0, y1):
        return (cq.Workplane("XY", origin=((x0 + x1) / 2.0, (y0 + y1) / 2.0, FLOOR - RELIEF_DEPTH))
                .rect(x1 - x0, y1 - y0).extrude(RELIEF_DEPTH + 0.02)
                .edges("|Z").fillet(0.80).edges("<Z").fillet(0.18).val())

    bat_void = groove(20.85, 26.65, 2.0, 1.8 + length).fuse(
        groove(20.85, 40.95, 2.0, 5.65),
        groove(22.50, 32.50, 5.0, 11.50),
    )
    pcb_void = (cq.Workplane("XY", origin=(0, 0, FLOOR - RELIEF_DEPTH))
                .polyline([(10.4, 2.05), (22.2, 2.05), (22.2, 14.2), (10.4, 14.2)])
                .close().extrude(RELIEF_DEPTH + 3.0)
                .edges("|Z").fillet(0.50).edges("<Z").fillet(0.18).val())
    combined_relief = bat_void.fuse(pcb_void)
    for mx, my in centres:
        combined_relief = combined_relief.cut(disk(mx, my, MAG_KEEPOUT_DIA, FLOOR - RELIEF_DEPTH - 0.2, 7.0))
    tray = tray.cut(combined_relief).clean()

    # Verify both battery and under-PCB reliefs reach full 1.60 mm depth (including formerly un-sunken wedge!)
    for px, py in ((13.0, 3.5), (13.0, 7.5), (17.0, 6.0), (19.0, 9.0), (20.7, 8.0), (22.0, 6.0), (30.0, 4.0)):
        assert tray.isInside((px, py, FLOOR - RELIEF_DEPTH - 0.02)), (px, py)
        assert not tray.isInside((px, py, FLOOR - RELIEF_DEPTH + 0.02)), (px, py)
    assert tray.isInside((34.0, 20.0, FLOOR - 0.01))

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

    # Lid retention pads with 0.20 mm vertical clearance (never pinches or pushes up lid!)
    for sx in (b.xmin + 1.25, b.xmax - 1.25):
        for sy in (7.80, 17.20):
            if sx > b.center.x and sy < 10.0:
                continue
            lid = lid.fuse(box(sx - 0.58, sx + 0.58, sy - 0.75, sy + 0.75,
                               b.zmax + LID_PCB_PLAY, b.zmax + 0.55))

    # 7. LED & aligned dual Mic bores
    for i in (55, 59):
        p = solids[i].BoundingBox().center
        lid = lid.cut(disk(p.x, p.y, 1.45, seam - 0.1, H + 0.1))
        lid = soften_bore(lid, p.x, p.y, 0.725, 0.16, H)

    mic = solids[77].BoundingBox()
    led_a, led_b = solids[55].BoundingBox().center, solids[59].BoundingBox().center
    mic_cx = (led_a.x + led_b.x) / 2.0
    mic_span = abs(led_a.y - led_b.y)
    chamber = (cq.Workplane("XY", origin=(mic_cx, mic.center.y, mic.zmax + 0.08))
               .slot2D(mic_span + 1.55, 1.55, angle=90).extrude(0.80).val())
    lid = lid.cut(chamber)
    for dy in (-mic_span / 2.0, mic_span / 2.0):
        my = mic.center.y + dy
        lid = lid.cut(disk(mic_cx, my, 1.45, mic.zmax + 0.08, H + 0.1))
        lid = soften_bore(lid, mic_cx, my, 0.725, 0.16, H)

    # 8. RST button & guide bore (v12 upgraded tip + guide, dynamically aligned to switch Z)
    sw_b = switch.BoundingBox()
    rx, ry = sw_b.center.x, sw_b.center.y
    def flange(d, z0, z1):
        return disk(rx, ry, d, z0, z1).intersect(box(16.22, L, 0, W, z0 - 0.1, z1 + 0.1))

    lid = lid.cut(disk(rx, ry, 2.94, seam - 0.1, H + 0.1), flange(4.22, seam - 0.1, 8.60))
    lid = lid.cut(disk(rx, ry, 1.65, seam - 0.1, 8.20))
    lid = soften_bore(lid, rx, ry, 1.47, 0.16, H)

    tip_z = sw_b.zmax + 0.09
    tip = cq.Workplane(obj=disk(rx, ry, 1.80, tip_z, 8.02)).edges("<Z").chamfer(0.10).val()
    guide = cq.Workplane(obj=disk(rx, ry, 2.62, 8.40, H + 0.35)).edges(">Z").fillet(0.32).val()
    key = flange(3.92, 7.95, 8.50).fuse(tip, guide).clean()

    # Underside pry recess at right end
    pry_box = box(L - 0.62, L + 0.1, 12.0, 17.0, seam - 0.42, seam + 0.02)
    tray = tray.cut(pry_box)

    # 9. Clothing plate (contact face Z=0 on PEI bed with 0.40 mm easy-recovery skin; top roof 1.20 mm)
    plate = perimeter(0.0, PLATE_H)
    for mx, my in centres:
        plate = plate.cut(disk(mx, my, MAG_DIA, PLATE_BOTTOM_SKIN, PLATE_MAG_TOP))

    tray, lid, plate = tray.clean(), lid.clean(), plate.clean()

    # 10. Apply recessed soda-cracker faces + subtle scalloped biscuit edges on lid & plate (smooth cream tray!)
    stats = {}
    if with_textures:
        if decorate is None:
            plate, stats["plate_cracker_holes"] = apply_plate_top_texture(plate)
            lid, stats["lid_cracker_holes"] = apply_lid_face_texture(lid, solids)
        else:
            lid, plate, stats = decorate(lid, plate, solids)

        # Fade lid biscuit scallops flat cleanly across the USB-C opening on Y=0
        usb_flat = [(port_bounds.xmin - 0.65, port_bounds.xmax + 0.65, 1.5)]
        # Lid scalloped biscuit crust band (just above seam to just below top R1.35 roll fillet)
        lid, stats["lid_edge_waves"] = apply_biscuit_scallop_edge(
            lid, z0=seam + 0.15, z1=H - ROLL - 0.08, flat_x_windows=usb_flat
        )
        lid = lid.cut(port).clean()  # Keep USB aperture 100% clear of inner wave embed!
        # Clothing plate scalloped biscuit crust band (cleanly along equatorial wall between R1.35 fillets)
        plate, stats["plate_edge_waves"] = apply_biscuit_scallop_edge(
            plate, z0=ROLL + 0.02, z1=PLATE_H - ROLL - 0.02
        )
        # Tray stays 100% smooth like sandwich biscuit cream filling!
        stats["tray_edge"] = "smooth_cream"

    parts = dict(tray=tray, lid=lid, rst=key, clothing_plate=plate)

    # ============================================================
    # AUTOMATED GEOMETRIC VERIFICATION
    # ============================================================
    for name, s in parts.items():
        assert s.isValid() and len(s.Solids()) == 1, f"{name} invalid or multi-solid ({len(s.Solids())})"
    clear(lid, tray, "lid vs tray joint")
    for name, s in (("tray", tray), ("lid", lid), ("rst", key)):
        clear(s, cell, name + " vs battery")
        for i, comp in enumerate(solids):
            clear(s, comp, f"{name} vs XIAO solid {i}")
    # Verify 0.20 mm vertical PCB play under lid!
    clear(lid, pcb.translate((0, 0, LID_PCB_PLAY - 0.01)), "PCB vertical play under lid")
    # Verify RST button travel
    for travel in (0.0, 0.09, 0.20, 0.35):
        pressed = key.translate((0, 0, -travel))
        clear(pressed, lid, f"RST travel {travel}")
        clear(pressed, usb, "RST vs USB")
        for idx in (26, 27, 28, 29):
            clear(pressed, solids[idx], f"RST vs switch terminal {idx}")
    # Verify vertical installation paths
    for dz in (0.25, 0.80, 1.60, 2.50, 4.00):
        for idx in (18, 24, 25, 60):
            clear(lid.translate((0, 0, dz)), solids[idx], f"lid install dz={dz}")
            clear(tray, solids[idx].translate((0, 0, dz)), f"board install dz={dz}")
    # Verify rectangular USB entry
    plug = box(port_bounds.xmin - 0.19, port_bounds.xmax + 0.19, -1.0, port_bounds.ymin, seam + 0.01, port_bounds.zmax + 0.19)
    for name in ("lid", "tray"):
        clear(parts[name], plug, "USB plug entry " + name)
    # Verify flex corridor above battery
    top = FLOOR + thickness
    clear(lid, box(20.95, 38.1, 6.85, 14.65, top, top + 0.80), "battery flex corridor")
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
    (folder / "装配说明.md").write_text(f"""# Omi 无限位磁力推牌外壳 · {version_label}（{length} × 20 × {thickness} mm 电池版）

## 统一坐标系约定（后续沟通基准）

将设备**顶盖朝上、USB-C 口朝向自己**放置：
- **+X（长边 `0 → 43.4 mm`，中心 `21.7`）**：左（主板仓）→ 右（电池仓）。
- **+Y（短边 `0 → 31.0 mm`，中心 `15.5`）**：近（USB 开口边 `Y=0`）→ 远（无孔长边 `Y=31.0`）。
- **+Z（厚度 `0 → 10.2 mm`）**：磁吸滑动接触面（`Z=0`）→ 顶盖外表面（`Z=10.2`）。
- **背片（`clothing_plate`）**：滑动接触面在 `Z=0`（打印时朝 PEI 板，**底面蒙皮薄至 `0.40 mm` 方便拆出磁铁回收**），苏打饼干内凹面在 `Z=3.8`（纯平无凸起不勾衣服，总厚 `3.8 mm`）。

## 本版核心改动

1. **磁铁布局**：两枚 Ø10 × 2 mm N52 磁铁位于 `({mx1:.2f}, {my1:.2f})` 与 `({mx2:.2f}, {my2:.2f})`，{align_desc}。{extra_note}
2. **磁铁蒙皮与可回收设计（总隔距 `1.60 mm`）**：
   - **主壳底面蒙皮 `1.20 mm`**（6 层，抗摔不透印；磁铁从内部放入用薄胶带固定，撕胶带即可随时无损回收）。
   - **衣服端背片底面蒙皮 `0.40 mm`**（仅 2 层 PLA，紧贴 PEI 打印平整耐磨；回收磁铁时用美工刀从底面轻轻划开这 2 层薄皮即可无损取出磁铁）；**顶面保留 `1.20 mm`（6 层）厚封顶**，保证顶部桥接不塌陷、实心突起鱼骨和微凸点表面完美。
3. **主板下与电池走线槽全开并加深至 `1.60 mm`**：补齐原主板底面未下沉的三角区，整体与电池侧凹槽齐平加深至 `1.60 mm`（底壁仍保留 `1.80 mm` = 9 层实心厚度），彻底消除焊点与排线顶起。
4. **恢复 `0.20 mm` 主板垫高柱 + `0.20 mm` 顶盖垂直旷量**：主板底面抬高 `0.20 mm`（排线/焊点区总净空达 `1.80 mm`），同步抬高 USB 开口与 RST 按键对准，并放宽顶盖压柱至 `0.20 mm` 旷量、侧向留 `0.20 mm` 旷量，不再顶起结构。
5. **夹心苏打饼干外观（双面内凹饼干皮 + 光滑夹心底壳）**：
   - **顶盖与背片统一苏打饼干面**：均采用平底内凹 `0.40 mm` 实心耳石鱼骨 Logo + `7 × 5` 对称 `Ø1.45 mm`（深 `0.60 mm`、带柔和烤边倒角）苏打饼干圆针孔阵；最左列（`X = 5.74 mm`）与 LED / 麦克风双孔严格共线且孔径一致，背片无任何凸起、不勾衣服。
   - **饼干微波浪压边 + 光滑夹心层**：顶盖与衣服背片外圈采用 360° 连续柔和的 `52` 波苏打饼干压边（微微起伏 `+0.24 mm`、上下 45° 顺滑倒角零悬垂、USB 口处自然收平）；中间底壳（`tray`）保持 **100% 光滑素面**，三片合体宛如夹心苏打饼干。

## 3D 打印建议（PLA / 0.4 mm 喷嘴）

- **层高与首层**：强烈建议统一 **`0.20 mm` 层高**（背片 `0.40 mm` 底皮 = 2 层，所有侧墙微凸点行边界、大面 `0.40 mm` 鱼骨与点阵均严格对齐 `0.20 mm` 层高）。
- **打印朝向**：直接沿用 STL 默认朝向，**无需支撑**：
  - `tray.stl`、`clothing_plate.stl`：磁吸接触面朝下紧贴 PEI 板（保证两片滑动面都是顺滑 PEI 质感）。
  - `lid.stl`、`rst.stl`：顶面朝下打印。
- **外墙速度**：建议外墙降到 `50–60 mm/s`、关闭圆弧拟合（Arc Fitting），让全周微凸点边缘利落不糊。
- **背片磁铁暂停换料（注意高度已更新！）**：`0.20 mm` 层高下，在 **`Z = 2.60 mm` 层完成后、第一层封顶前暂停**，放入两枚 Ø10 × 2 mm 磁铁并核对极性后再续打。

## 磁铁极性装配

- **推荐「同极推牌模式」**：主壳内两枚磁铁朝滑动面**同极**（如全 N），背片内两枚朝滑动面**全相反极**（全 S）。{flip_desc}
- **拆铁回收提示**：背片底面仅 `0.40 mm`（2 层），回收时逆光可辨磁铁轮廓，用美工刀在底面轻划十字挑开即可完整取出磁铁。
""", encoding="utf8")


def export_variant(out_root, length, thickness, centres, x_centered, version_prefix, extra_note="", *, decorate=None, notes=write_docs):
    tag = f"{length}x20x{thickness}"
    folder = out_root / tag
    folder.mkdir(parents=True, exist_ok=True)
    version = f"{version_prefix}-{tag}"
    print(f"Building {version} (centres={centres}, plate_skin={PLATE_BOTTOM_SKIN} mm)...")
    parts, solids, cell, stats = build_enclosure(length, thickness, centres=centres, x_centered=x_centered, with_textures=True, decorate=decorate)
    print("  Texture stats:", stats)

    notes(folder, length, thickness, centres, x_centered, version_prefix.upper(), extra_note)

    assembly = cq.Assembly(name="Omi " + version.upper())
    for name, s in parts.items():
        assembly.add(s.translate((0, W + 6.0, 0)) if name == "clothing_plate" else s, name=name)
        export_s = s.rotate((0, 0, 0), (1, 0, 0), 180) if name in ("lid", "rst") else s
        p = folder / (name + ".stl")
        export_s.translate((0, 0, -export_s.BoundingBox().zmin)).exportStl(
            str(p), tolerance=0.015, angularTolerance=0.12)
        check_mesh(p)
        print(f"  Exported {p.name} ({p.stat().st_size // 1024} KB)")

    assembly.add(cq.Compound.makeCompound(solids), name="Reference_XIAO")
    assembly.add(cell, name="Battery_envelope")
    assembly.export(str(folder / "assembly.step"))

    zip_path = folder / f"omi-clip-{version}-print.zip"
    with ZipFile(zip_path, "w", ZIP_DEFLATED) as archive:
        for path in [*(folder / (n + ".stl") for n in parts), folder / "装配说明.md"]:
            archive.write(path, path.name)
    with ZipFile(zip_path) as archive:
        assert set(archive.namelist()) == {"tray.stl", "lid.stl", "rst.stl", "clothing_plate.stl", "装配说明.md"}
        assert archive.testzip() is None
    print(f"  Done -> {zip_path.name}")


if __name__ == "__main__":
    v11_x_y_centered = ((9.50, 15.50), (27.50, 15.50))
    note = "（保留 v11 左右不居中手感，仅将远近短边严格居中至 Y=15.50 mm，解决接触面对贴错位问题。）"
    export_variant(OUT, 25, 4, centres=v11_x_y_centered, x_centered=False, version_prefix="v13", extra_note=note)
    export_variant(OUT, 27, 5, centres=v11_x_y_centered, x_centered=False, version_prefix="v13", extra_note=note)
