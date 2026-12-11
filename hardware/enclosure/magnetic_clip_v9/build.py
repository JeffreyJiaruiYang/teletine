"""Close-fit rectangular USB aperture; the tray seam forms its bottom edge."""
from pathlib import Path
import runpy

OUT=Path(__file__).resolve().parent
v8=runpy.run_path(str(OUT.parent/"magnetic_clip_v8"/"build.py"))
base=v8["base"]


def flat_front(rounded_cell=False, cell_growth=(0,0), shell_growth=None, align_mic=False, flat_seat=False, mount=None):
    parts,solids,cell=v8["recessed_tray"](rectangular_usb=True,rounded_cell=rounded_cell,cell_growth=cell_growth,shell_growth=shell_growth,align_mic=align_mic,flat_seat=flat_seat,mount=mount)
    face=min((f for f in solids[18].Faces() if f.geomType()=="PLANE" and
              abs(f.normalAt().y)>.999),key=lambda f:f.Center().y)
    b=face.outerWire().BoundingBox()
    lower=b.zmin-.20
    # Full rectangular free area, including the four corners, at the facade.
    plug=base["box"](b.xmin-.19,b.xmax+.19,-1,b.ymin,lower+.01,b.zmax+.19)
    for name in ("lid","tray"):
        base["clear"](parts[name],plug,"rectangular entry "+name)
    for x in (b.xmin-.4,b.center.x,b.xmax+.4):
        assert parts["tray"].isInside((x,.15,lower-.025))
        assert not parts["tray"].isInside((x,.15,lower+.025))
    return parts,solids,cell


if __name__=="__main__":
    base["main"](flat_front,OUT,"v9")
