"""Generate the low-profile Omi enclosure. All dimensions are millimetres."""

from pathlib import Path

import cadquery as cq


OUT = Path(__file__).resolve().parent
LENGTH, WIDTH, HEIGHT = 55.3, 38.8, 9.0
CORNER, WALL, FLOOR, SEAM = 3.4, 1.4, 1.2, 7.8
MAGNET_X, MAGNET_Y = (-3.75, 14.25), -1.0
MAGNET_DIAMETER, MAGNET_DEPTH, MAGNET_SKIN = 10.35, 2.20, 0.60
SCREWS = ((-25.8, -14.5), (-25.8, 14.5), (19, -16.65), (19, 16.65))
EYE_X = -25.8
USB_Y = -5.7
PCB_BOTTOM = 3.05
MIC_HOLES = ((5.9, -10.25), (7.55, -10.25), (9.2, -10.25))
RESET_XY = (23.87, 0.01)
SWITCH_Y = 11.0
SWITCH_FACE = 23.85
SWITCH_SLOT = 5.2


def block(x0, x1, y0, y1, z0, z1):
    return cq.Solid.makeBox(x1 - x0, y1 - y0, z1 - z0, cq.Vector(x0, y0, z0))


def cylinder(x, y, radius, z0, z1):
    return cq.Solid.makeCylinder(radius, z1 - z0, cq.Vector(x, y, z0))


def rounded_frame(length, width, radius, z0, z1):
    return (cq.Workplane("XY").workplane(offset=z0)
            .rect(length, width).extrude(z1 - z0).edges("|Z").fillet(radius).val())


def switch_clearance():
    # Bare lever: 1.3 mm wide, 1.5 mm high, 3 mm total travel.
    # A separate shallow recess lets a thumbnail reach the lever without a projecting knob.
    y = SWITCH_Y
    return (
        block(SWITCH_FACE - 0.02, 28.0, y - SWITCH_SLOT / 2, y + SWITCH_SLOT / 2, 2.19, 4.31),
        block(26.62, 28.0, y - 4.65, y + 4.65, 1.72, 4.78),
    )


def make_base():
    outer = rounded_frame(LENGTH, WIDTH, CORNER, 0, SEAM)
    inner = rounded_frame(LENGTH - 2 * WALL, WIDTH - 2 * WALL, CORNER - WALL, FLOOR, SEAM + 0.1)
    base = outer.cut(inner)
    supports = [
        # Battery rails leave room for pouch seams and wire exit toward the right.
        block(-23.5, -6.8, -17.8, -16.5, 1.10, 2.80),
        block(-23.5, -6.8, 16.5, 17.8, 1.10, 2.80),
        block(-22.8, -21.4, -16.6, 16.6, 1.10, 2.80),
        # Board seats support the PCB plane from below. Side tabs locate it in plan.
        block(23.2, 25.9, -12.3, -11.2, 1.10, PCB_BOTTOM),
        block(23.2, 25.9, 0.7, 1.8, 1.10, PCB_BOTTOM),
        block(5.0, 6.5, -6.8, -5.3, 1.10, PCB_BOTTOM),
        block(3.4, 4.55, -6.8, -5.3, 1.10, 4.25),
        block(8.0, 11.0, -15.8, -14.80, 1.10, 4.10),
        block(8.0, 11.0, 3.40, 4.40, 1.10, 4.10),
        # Remy-style switch shelf and end stops. The lid carries the hold-down.
        block(20.0, 24.1, 6.20, 15.80, 1.10, 1.50),
        block(20.0, 24.05, 5.45, 6.55, 1.10, 5.05),
        block(20.0, 24.05, 15.45, 16.55, 1.10, 5.05),
        block(SWITCH_FACE + 0.04, 26.4, 6.20, 15.80, 1.10, 5.05),
    ]
    supports += [cylinder(x, MAGNET_Y, 6.25, 1.10, MAGNET_SKIN + MAGNET_DEPTH) for x in MAGNET_X]
    supports += [cylinder(x, y, 1.65, 1.10, SEAM).intersect(outer) for x, y in SCREWS]
    supports.append(cylinder(EYE_X, 0, 1.82, 1.10, SEAM).intersect(outer))
    base = base.fuse(*supports)

    # Open to the split line so this edge needs no long bridge during printing.
    usb = block(24.0, 28.0, USB_Y - 5.6, USB_Y + 5.6, 2.85, SEAM + 0.1)
    cuts = [usb, *switch_clearance(), cylinder(EYE_X, 0, 0.95, -0.1, SEAM + 0.1)]
    cuts += [cylinder(x, MAGNET_Y, MAGNET_DIAMETER / 2, MAGNET_SKIN, 2.81) for x in MAGNET_X]
    cuts += [cylinder(x, y, 0.675, 2.7, SEAM + 0.1) for x, y in SCREWS]
    return base.cut(*cuts).clean()


def make_lid():
    lid = rounded_frame(LENGTH, WIDTH, CORNER, SEAM, HEIGHT)
    lid = lid.fuse(
        block(21.5, 23.4, 9.0, 13.0, 5.20, SEAM + 0.05),
        block(19.65, 20.15, 14.10, 15.00, 4.35, SEAM + 0.05),
    )
    holes = [cylinder(x, y, 0.62, SEAM - 0.05, HEIGHT + 0.1) for x, y in MIC_HOLES]
    holes.append(cylinder(*RESET_XY, 0.95, SEAM - 0.05, HEIGHT + 0.1))
    holes.append(cylinder(EYE_X, 0, 0.95, SEAM - 0.05, HEIGHT + 0.1))
    for x, y in SCREWS:
        holes.append(cylinder(x, y, 0.9, SEAM - 0.05, HEIGHT + 0.1))
        holes.append(cq.Solid.makeCone(0.90, 1.55, 0.65, cq.Vector(x, y, HEIGHT - 0.65)))
    return lid.cut(*holes).clean()


def volume(shape):
    return sum(s.Volume() for s in shape.Solids())


def check_clearance(base, lid):
    cases = {"base/lid": base.intersect(lid)}
    # Pack envelope includes 0.2 mm in plan and 0.2 mm on top of the nominal cell.
    battery = block(-23.9, 1.3, -17.6, 17.6, 2.80, 7.00)
    body = block(20.35, SWITCH_FACE, 6.75, 15.25, 1.50, 5.00)
    lever = block(SWITCH_FACE, 27.35, SWITCH_Y - 2.15, SWITCH_Y + 2.15, 2.50, 4.00)
    for name, part in (("battery", battery), ("switch body", body), ("lever travel", lever)):
        cases[f"base/{name}"] = base.intersect(part)
        cases[f"lid/{name}"] = lid.intersect(part)
    for x in MAGNET_X:
        disk = cylinder(x, MAGNET_Y, 5.0, MAGNET_SKIN + 0.06, MAGNET_SKIN + 2.06)
        cases[f"base/magnet at {x}"] = base.intersect(disk)
    for name, intersection in cases.items():
        overlap = volume(intersection)
        if overlap > 0.001:
            raise ValueError(f"{name}: {overlap:.4f} mm³ interference")


def main():
    base, lid = make_base(), make_lid()
    check_clearance(base, lid)
    printed_lid = lid.rotate((0, 0, 0), (1, 0, 0), 180).translate((0, 0, HEIGHT))
    for name, part in (("base", base), ("lid", printed_lid)):
        if not part.isValid() or len(part.Solids()) != 1:
            raise ValueError(f"{name} is not a single valid solid")
        bbox = part.BoundingBox()
        print(f"{name}: {bbox.xlen:.2f} x {bbox.ylen:.2f} x {bbox.zlen:.2f} mm, Z min {bbox.zmin:.4f}")
        part.exportStl(str(OUT / f"omi-{name}.stl"), tolerance=0.025, angularTolerance=0.12)
    assembly = cq.Assembly(name="Omi magnetic base")
    assembly.add(base, name="Base", color=cq.Color(0.15, 0.22, 0.28))
    assembly.add(lid, name="Lid", color=cq.Color(0.82, 0.87, 0.89))
    assembly.export(str(OUT / "omi-assembly.step"))


if __name__ == "__main__":
    main()
