"""STEP-referenced Omi enclosure. All dimensions in millimetres."""
from pathlib import Path
import runpy
from zipfile import ZIP_DEFLATED, ZipFile
import cadquery as cq

OUT = Path(__file__).resolve().parent
REF = OUT.parent / "reference" / "XIAO-nRF52840 v15.step"
common = runpy.run_path(str(OUT.parent / "magnetic_clip_v2" / "build.py"))
box, disk, outline, check_mesh = [common[k] for k in ("box","disk","outline","check_mesh")]
L,W,H = 43.4,29.0,9.4
SEAM,FLOOR = 4.75,3.6
MX = (9.5,27.5)


def place(shape):
    return (shape.rotate((0,0,0),(1,0,0),90).rotate((0,0,0),(0,0,1),-90)
            .translate((5.33,14,4.25)))


def relief(s,xy,z):
    b=s.BoundingBox()
    return box(b.xmin-xy,b.xmax+xy,b.ymin-xy,b.ymax+xy,SEAM-.1,b.zmax+z)


def ring(z0,z1,i,j,perimeter=outline):
    return perimeter(z0,z1,i).cut(perimeter(z0-.1,z1+.1,j))


def bump(x,pocket=False):
    # A lower entry ramp and a shallower retaining bevel; constant contact
    # width instead of thin cantilevers across the electronics compartment.
    g=.10 if pocket else 0
    pts=[(1.35,5.16-g),(1.30,5.16-g),(.95-g,5.37-g),
         (.95-g,5.48+g),(1.30,5.96+g),(1.35,5.96+g)]
    return cq.Workplane("YZ",origin=(x-2.4-g,0,0)).polyline(pts).close().extrude(4.8+2*g).val()


def case(perimeter=outline, mouth_round=0, usb_wall_support=False, rectangular_usb=False, rounded_cell=False, cell_growth=(0,0), shell_growth=None, flat_seat=False, mount=None):
    if shell_growth is None:
        shell_growth=cell_growth
    length_gain,thickness_gain=cell_growth
    centres=mount.centres if mount else [(x,W/2) for x in MX]
    height=H+shell_growth[1]
    source=cq.importers.importStep(str(REF)).val()
    solids=[place(s) for s in source.Solids()]
    if flat_seat:
        offset=FLOOR-solids[60].BoundingBox().zmin
        solids=[s.translate((0,0,offset)) for s in solids]
    pcb,usb,shield,switch=solids[60],solids[18],solids[24],solids[25]
    b=pcb.BoundingBox()
    assert abs(b.xlen-17.78)<.01 and abs(b.ylen-20.955)<.01
    # Face closest to the outside of the USB socket in the actual STEP.
    face=min((f for f in usb.Faces() if f.geomType()=="PLANE" and
              abs(f.normalAt().y)>.999),key=lambda f:f.Center().y)
    w=face.outerWire()
    assert abs(w.BoundingBox().xlen-8.94)<.01 and abs(w.BoundingBox().zlen-3.21)<.01
    port_bounds=w.BoundingBox()
    seam=port_bounds.zmin-.20 if rectangular_usb else SEAM
    mouth=w.offset2D(.24)[0]
    assert mouth.BoundingBox().xlen>w.BoundingBox().xlen
    port=cq.Solid.extrudeLinear(mouth,[],cq.Vector(0,-3,0)).fuse(
        cq.Solid.extrudeLinear(mouth,[],cq.Vector(0,1.15,0)))
    if rectangular_usb:
        port=box(port_bounds.xmin-.20,port_bounds.xmax+.20,-2,1.42,seam-.001,port_bounds.zmax+.20)
    elif mouth_round:
        # Quarter-round entry at the outside face, tapering to the original
        # reference cut at full depth.
        import math
        sections=[]
        for angle in (0,15,35,55,75,90):
            t=math.radians(angle)
            delta=mouth_round*(1-math.sin(t))
            section=mouth.offset2D(delta)[0] if delta>1e-6 else mouth
            sections.append(section.translate((0,mouth_round*(1-math.cos(t))-face.Center().y,0)))
        port=port.fuse(cq.Solid.makeLoft(sections))
    usb_inside=relief(usb,.22,.22).intersect(box(0,L,1.10,W,0,height))
    cell=box(21.05,41.05,2,27+length_gain,FLOOR,FLOOR+4+thickness_gain)
    cell_space=box(20.8,41.30,1.75,27.25+length_gain,FLOOR,FLOOR+4.40+thickness_gain)
    if rounded_cell:
        cell_space=(cq.Workplane(obj=cell_space).edges("|Z").fillet(.50)
                    .edges("<Z").fillet(.14).edges(">Z").fillet(.25).val())
    pcb_space=box(b.xmin-.12,b.xmax+.12,b.ymin-.12,b.ymax+.12,FLOOR,b.zmax+.36)
    wire=box(18.45,23.0,9.5,15.6,FLOOR,6.65)
    tray=perimeter(mount.bottom if mount else 0,seam)
    rim=ring(seam-.08,6.25,1.30,2.60,perimeter)
    lid=perimeter(seam,height).cut(ring(seam-.1,6.38,1.18,2.73,perimeter))
    for y in (8,21):
        for right_end in (False,True):
            def at_end(s):
                s=s.rotate((0,0,0),(0,0,1),-90).translate((0,y,0))
                return s.mirror("YZ",(L/2,0,0)) if right_end else s
            det,slot=at_end(bump(0)),at_end(bump(0,True))
            rim=rim.fuse(det)
            lid=lid.cut(slot)
    tray=tray.fuse(rim)
    for void in (pcb_space,cell_space,wire,usb_inside,port):
        tray,lid=tray.cut(void),lid.cut(void)
    tray=tray.cut(box(b.xmin-.12,b.xmax+.12,b.ymin-.12,b.ymax+.12,seam,7))
    # Split the port at its horizontal centre so its lower lip cannot catch
    # the socket during vertical lid installation.
    if not rectangular_usb:
        sill=box(6.15,16.73,-.1,1.12,seam-.015,w.BoundingBox().center.z)
        tray=tray.fuse(lid.intersect(sill))
        lid=lid.cut(sill)
    # Shield clearance from the measured V1 gap (2 mm minus the requested 1).
    lid=lid.cut(relief(shield,.32,1.0))
    tray=tray.cut(relief(switch,.23,.30))
    for i in (25,33,52,53,54,55,59,76):
        lid=lid.cut(relief(solids[i],.23,.30))
    for x,y in centres:
        tray=tray.cut(disk(x,y,10.3,FLOOR-2.2,FLOOR+.02))
    # Supported pads sandwich the PCB laminate on component-free margins.
    # Close-fitting lands provide positive X/Y stops at insertion/withdrawal.
    for x in (b.xmin+1.25,b.xmax-1.25):
        for y in (7.8,17.2):
            if usb_wall_support and x>b.center.x and y<10:
                continue
            if not flat_seat:
                tray=tray.fuse(box(x-.58,x+.58,y-.75,y+.75,FLOOR-.02,b.zmin))
            lid=lid.fuse(box(x-.58,x+.58,y-.75,y+.75,b.zmax+.035,b.zmax+.42))
    if not flat_seat:
        for y in (8,17):
            for lo,hi in ((b.xmin-.18,b.xmin-.035),(b.xmax+.035,b.xmax+.18)):
                if usb_wall_support and lo>b.center.x and y<10:
                    continue
                tray=tray.fuse(box(lo,hi,y-1.25,y+1.25,FLOOR-.02,seam))
        for x in (8.8,14.6):
            for lo,hi in ((b.ymin-.18,b.ymin-.035),(b.ymax+.035,b.ymax+.18)):
                tray=tray.fuse(box(x-.8,x+.8,lo,hi,FLOOR-.02,seam))
    for i in (55,59,77):
        p=solids[i].BoundingBox().center
        lid=lid.cut(disk(p.x,p.y,1.45 if i!=77 else 1.35,seam-.1,height+.1))
    p=switch.BoundingBox().center
    def flange(d,z0,z1):
        return disk(p.x,p.y,d,z0,z1).intersect(box(16.22,L,0,W,z0-.1,z1+.1))
    lid=lid.cut(disk(p.x,p.y,2.94,seam-.1,height+.1),flange(4.22,seam-.1,8.6))
    key=flange(3.92,7.95,8.5).fuse(disk(p.x,p.y,1.20,switch.BoundingBox().zmax+.09,8.02),
                                      disk(p.x,p.y,2.54,8.40,height+.35))
    # Relieve for button motion next to the USB metal without opening the roof.
    lid=lid.cut(disk(p.x,p.y,1.65,seam-.1,8.2))
    # Small underside pry recess at the battery end. Visible seam stays flush.
    tray=tray.cut(box(L-.62,L+.1,12,17,seam-.42,seam+.02))
    plate=perimeter(0,mount.plate_height if mount else 3.4)
    for x,y in centres:
        plate=plate.cut(disk(x,y,10.3,.6,2.8))
    return dict(tray=tray.clean(),lid=lid.clean(),rst=key.clean(),clothing_plate=plate),solids,cell


def clear(a,b,label):
    if sum(s.Volume() for s in a.intersect(b).Solids())>1e-5:
        raise ValueError(label)


def main(parts_fn=case,out=OUT,version="v3",insert_fn=None):
    parts,solids,cell=parts_fn()
    tray,lid,key,plate=parts.values()
    for name,s in parts.items():
        assert s.isValid() and len(s.Solids())==1,name
    clear(lid,tray,"joint")
    for name,s in (("tray",tray),("lid",lid),("button",key)):
        clear(s,cell,name+" battery")
        for i,comp in enumerate(solids):
            clear(s,comp,f"{name} STEP component {i}")
    clear(key,lid,"button")
    clear(key.translate((0,0,-.35)),lid,"button motion")
    for dz in (.25,.8,1.6,2.5,4):
        for idx in (18,24,25,60):
            clear(lid.translate((0,0,dz)),solids[idx],"lid installation")
            clear(tray,solids[idx].translate((0,0,dz)),"board installation")
    assert lid.translate((0,0,.32)).intersect(tray).Volume()>.02
    if insert_fn:
        insert,small_cell=insert_fn()
        assert insert.isValid() and len(insert.Solids())==1
        for name,s in (("tray",tray),("lid",lid),("old battery",small_cell)):
            clear(insert,s,"insert and "+name)
        for s in (tray,lid):
            clear(s,small_cell,"small battery")
        parts["battery_insert"]=insert
        cell=small_cell
    assembly=cq.Assembly(name="Omi "+version.upper())
    for name,s in parts.items():
        assembly.add(s.translate((0,W+5,0)) if name=="clothing_plate" else s,name=name)
        if name in ("lid","rst","battery_insert"):
            s=s.rotate((0,0,0),(1,0,0),180)
        p=out/(name+".stl")
        s.translate((0,0,-s.BoundingBox().zmin)).exportStl(str(p),tolerance=.012,angularTolerance=.10)
        check_mesh(p)
    assembly.add(cq.Compound.makeCompound(solids),name="Reference_XIAO")
    assembly.add(cell,name="Battery_envelope")
    assembly.export(str(out/"assembly.step"))
    with ZipFile(out/("omi-clip-"+version+"-print.zip"),"w",ZIP_DEFLATED) as archive:
        for path in [*(out/(n+".stl") for n in parts),out/"装配说明.md"]:
            archive.write(path,path.name)


if __name__=="__main__":
    main()
