"""Three connected microphone openings and a wider lower USB surround."""
from pathlib import Path
import runpy
import cadquery as cq

OUT=Path(__file__).resolve().parent
v5=runpy.run_path(str(OUT.parent/"magnetic_clip_v5"/"build.py"))
base=v5["base"]
PITCH=2.2


def revised_parts(two_holes=False,support_end=4.95,rectangular_usb=False, rounded_cell=False, cell_growth=(0,0), shell_growth=None, align_mic=False, flat_seat=False, mount=None):
    if shell_growth is None:
        shell_growth=cell_growth
    parts,solids,cell=v5["parts_with_channel"](support_end=support_end,rectangular_usb=rectangular_usb,rounded_cell=rounded_cell,cell_growth=cell_growth,shell_growth=shell_growth,flat_seat=flat_seat,mount=mount)
    height=base["H"]+shell_growth[1]
    lid=parts["lid"]
    mic=solids[77].BoundingBox()
    x,y=mic.center.x,mic.center.y
    # Cut from inside to the existing mic pocket; retain material between
    # the three exterior holes and round their exposed mouths equally.
    span=PITCH if two_holes else 2*PITCH
    centre_x=x
    if align_mic:
        led_a,led_b=(solids[i].BoundingBox().center for i in (55,59))
        centre_x=(led_a.x+led_b.x)/2
        span=abs(led_a.y-led_b.y)
    chamber=(cq.Workplane("XY",origin=(centre_x,y,mic.zmax+.08))
             .slot2D(span+1.55,1.55,angle=90 if align_mic else 0).extrude(.80).val())
    if two_holes:
        # Close the inherited central bore above the plenum before drilling
        # the two symmetric outlets. Include its original flared rim.
        lid=lid.fuse(base["disk"](x,y,1.80,mic.zmax+.86,height)).clean()
    lid=lid.cut(chamber)
    offsets=(-span/2,span/2)
    centres=[(centre_x,y+d) if align_mic else (x+d,y) for d in offsets]
    for cx,cy in centres:
        hole=base["disk"](cx,cy,1.35,mic.zmax+.08,height+.1)
        lid=v5["v4"]["soften_bore"](lid.cut(hole),cx,cy,.675,.16,height)
    for cx,cy in centres:
        base["clear"](lid,base["disk"](cx,cy,.8,mic.zmax+.1,height+.05),"mic bore")
    base["clear"](lid,chamber,"mic passage")
    base["clear"](lid,base["disk"](x,y,.7,mic.zmax,mic.zmax+.87),"microphone entry")
    if two_holes:
        assert lid.isInside((x,y,height-.05))

    # Reassign the two wider shoulders from lid to tray. Keeping the split
    # at the socket centreline preserves vertical board insertion.
    if rectangular_usb:
        parts["lid"]=lid.clean()
        return parts,solids,cell
    sill=base["box"](5.50,17.38,-.10,1.32,base["SEAM"]-.015,6.855)
    extension=lid.intersect(sill)
    assert extension.Volume()>1
    parts["tray"]=parts["tray"].fuse(extension).clean()
    parts["lid"]=lid.cut(sill).clean()
    return parts,solids,cell


if __name__=="__main__":
    base["main"](revised_parts,OUT,"v6")
