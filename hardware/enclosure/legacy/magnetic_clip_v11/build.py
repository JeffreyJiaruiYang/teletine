"""One shell for 25 x 20 x 4 and 27 x 20 x 5 mm finished packs."""
from pathlib import Path
import runpy
import cadquery as cq

OUT=Path(__file__).resolve().parent
v9=runpy.run_path(str(OUT.parent/"magnetic_clip_v9"/"build.py"))
base=v9["base"]
box=base["box"]


def universal_case():
    parts,solids,cell=v9["flat_front"](rounded_cell=True,cell_growth=(2,1))
    assert abs(cell.BoundingBox().ylen-27)<1e-5 and abs(cell.BoundingBox().zlen-5)<1e-5
    # With both packs the flex exit remains on the same USB-side datum.
    for dz in (0,1):
        wire=box(20.95,38.1,6.85,14.65,7.60+dz,8.40+dz)
        base["clear"](parts["lid"],wire,"flex above cell")
    return parts,solids,cell


def small_battery_insert():
    old_cell=box(21.05,41.05,2,27,3.6,7.6)
    cap=box(21.30,40.80,2.30,28.94,7.90,8.85)
    # Open-ended relief for the ribbon path, including the protection board.
    cap=cap.cut(box(20,39.85,5.47,16.03,7,9))
    cap=cq.Workplane(obj=cap).edges("|Z").fillet(.40).val()
    stop=(cq.Workplane(obj=box(21.65,40.45,27.20,28.90,3.72,8.12))
          .edges("|Z").fillet(.45).edges("<Z").fillet(.24).val())
    insert=cap.fuse(stop).clean()
    base["clear"](insert,box(20.95,38.1,6.85,14.65,7.60,8.40),"old battery flex")
    return insert,old_cell


if __name__=="__main__":
    base["main"](universal_case,OUT,"v11",insert_fn=small_battery_insert)
