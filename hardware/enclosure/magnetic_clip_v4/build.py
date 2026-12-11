"""Pocket-friendly edge treatment for the STEP-referenced V3 enclosure."""
from pathlib import Path
from functools import partial
import math
import runpy
import cadquery as cq

OUT=Path(__file__).resolve().parent
base=runpy.run_path(str(OUT.parent/"magnetic_clip_v3"/"build.py"))
L,W,H=base["L"],base["W"],base["H"]
CORNER,ROLL=5.4,1.35


def perimeter(z0,z1,inset=0,width=W):
    profile=(cq.Workplane("XY",origin=(L/2,width/2,z0))
            .rect(L-2*inset,width-2*inset).extrude(z1-z0)
            .edges("|Z").fillet(CORNER-inset))
    if inset==0:
        edges=">Z or <Z" if (z0==0 and z1<=3.8) else ("<Z" if z0<1 else ">Z")
        profile=profile.edges(edges).fillet(ROLL)
    return profile.val()


def soften_bore(s,x,y,radius,roll,height=H):
    # Solid of revolution for the top quarter-round of a through hole.
    mid=roll/math.sqrt(2)
    cutter=(cq.Workplane("XZ",origin=(x,y,0)).moveTo(0,height-roll)
            .lineTo(radius,height-roll).threePointArc((radius+roll-mid,height-roll+mid),(radius+roll,height))
            .lineTo(radius+roll,height+.1).lineTo(0,height+.1).close().revolve().val())
    return s.cut(cutter)


def rounded_parts(usb_wall_support=False, rectangular_usb=False, rounded_cell=False, cell_growth=(0,0), shell_growth=None, flat_seat=False, mount=None):
    if shell_growth is None:
        shell_growth=cell_growth
    parts,solids,cell=base["case"](partial(perimeter,width=W+shell_growth[0]),mouth_round=.20,usb_wall_support=usb_wall_support, rectangular_usb=rectangular_usb,rounded_cell=rounded_cell,cell_growth=cell_growth,shell_growth=shell_growth,flat_seat=flat_seat,mount=mount)
    for i,r in ((25,1.47),(55,.725),(59,.725),(77,.675)):
        p=solids[i].BoundingBox().center
        parts["lid"]=soften_bore(parts["lid"],p.x,p.y,r,.16,H+shell_growth[1]).clean()
    parts["rst"]=cq.Workplane(obj=parts["rst"]).edges(">Z").fillet(.32).val()
    for x,y in (mount.centres if mount else [(x,W/2) for x in base["MX"]]):
        assert parts["clothing_plate"].isInside((x,y,.31))
        assert parts["clothing_plate"].isInside((x,y,3.10))
        assert not parts["clothing_plate"].isInside((x,y,1.60))
    return parts,solids,cell


if __name__=="__main__":
    base["main"](rounded_parts,OUT,"v4")
