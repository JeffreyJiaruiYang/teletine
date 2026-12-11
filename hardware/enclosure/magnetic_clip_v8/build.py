"""Battery protection-board relief and a shorter lower wall support."""
from pathlib import Path
import runpy
import cadquery as cq

OUT=Path(__file__).resolve().parent
v6=runpy.run_path(str(OUT.parent/"magnetic_clip_v6"/"build.py"))
base=v6["base"]


def recessed_tray(rectangular_usb=False, rounded_cell=False, cell_growth=(0,0), shell_growth=None, align_mic=False, flat_seat=False, mount=None):
    parts,solids,cell=v6["revised_parts"](two_holes=True,support_end=4.55,rectangular_usb=rectangular_usb,rounded_cell=rounded_cell,cell_growth=cell_growth,shell_growth=shell_growth,align_mic=align_mic,flat_seat=flat_seat,mount=mount)
    floor=base["FLOOR"]
    # Local L-shaped relief at the wired side and adjacent USB-side corner.
    def recess(x0,x1,y0,y1):
        pocket=(cq.Workplane("XY",origin=((x0+x1)/2,(y0+y1)/2,floor-.40))
                .rect(x1-x0,y1-y0).extrude(.40).edges("|Z").fillet(.40))
        if rounded_cell:
            pocket=pocket.edges("<Z").fillet(.14)
        return pocket.val()
    pocket=recess(20.85,24.65,2.0,26.8+cell_growth[0]).fuse(recess(20.85,40.95,2.0,5.65))
    for x,y in (mount.centres if mount else [(x,base["W"]/2) for x in base["MX"]]):
        pocket=pocket.cut(base["disk"](x,y,11.5,floor-.5,floor+.1))
    tray=parts["tray"].cut(pocket).clean()
    for x,y in ((22,6),(30,4),(22,24)):
        assert tray.isInside((x,y,floor-.41)) and not tray.isInside((x,y,floor-.39))
    assert tray.isInside((36,21,floor-.01))
    for x,y in (mount.centres if mount else [(x,base["W"]/2) for x in base["MX"]]):
        assert tray.isInside((x,y,floor-2.21)) and not tray.isInside((x,y,floor-2.19))
    parts["tray"]=tray
    return parts,solids,cell


if __name__=="__main__":
    base["main"](recessed_tray,OUT,"v8")
