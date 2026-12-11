"""V4 with a continuous battery flex channel and a wall-rooted PCB stop."""
from pathlib import Path
import runpy
import cadquery as cq

OUT=Path(__file__).resolve().parent
v4=runpy.run_path(str(OUT.parent/"magnetic_clip_v4"/"build.py"))
base=v4["base"]
box,clear=base["box"],base["clear"]


def parts_with_channel(support_end=4.95, rectangular_usb=False, rounded_cell=False, cell_growth=(0,0), shell_growth=None, flat_seat=False, mount=None):
    parts,solids,cell=v4["rounded_parts"](usb_wall_support=True, rectangular_usb=rectangular_usb,rounded_cell=rounded_cell,cell_growth=cell_growth,shell_growth=shell_growth,flat_seat=flat_seat,mount=mount)
    tray,lid=parts["tray"],parts["lid"]
    b=solids[60].BoundingBox()
    # Continue the PCB bearing surface back into the USB-side wall. The
    # taller outside rail locates the laminate edge during plug insertion.
    if not flat_seat:
        shelf=box(b.xmax-1.65,b.xmax+.37,1.25,support_end,3.59,b.zmin)
        stop=box(b.xmax+.035,b.xmax+.37,1.25,support_end,3.59,4.75)
        clamp=box(b.xmax-1.65,b.xmax-.45,3.75,4.95,b.zmax+.035,b.zmax+.43)
        tray=tray.fuse(shelf,stop)
        lid=lid.fuse(clamp)
    # Local relief over the cell, rounded in plan. The same cut opens the
    # partition all the way down to the floor so a folded tail can turn up.
    channel=(cq.Workplane("XY",origin=(28.75,10.75,3.6))
             .rect(21.5,10.0).extrude(4.95+cell_growth[1]).edges("|Z").fillet(1)
             .edges(">Z").fillet(.30).val())
    parts["tray"]=tray.cut(channel).clean()
    parts["lid"]=lid.cut(channel).clean()
    # A test envelope includes the low exit, the turn beside the cell, and a
    # 0.80 mm-high strip over the taped pouch. Dimensions are trial values.
    flex=box(19,21.0,6.85,14.65,5.45,8.40).fuse(
        box(20.95,38.1,6.85,14.65,7.60,8.40))
    for name in ("tray","lid"):
        clear(parts[name],flex,"flex corridor: "+name)
    for d in (() if flat_seat else ((.10,0,0),(-.10,0,0),(0,.10,0),(0,-.10,0),(0,0,.10),(0,0,-.10))):
        board=solids[60].translate(d)
        assert any(s.intersect(board).Volume()>1e-5 for s in (parts["tray"],parts["lid"])),d
    return parts,solids,cell


if __name__=="__main__":
    base["main"](parts_with_channel,OUT,"v5")
