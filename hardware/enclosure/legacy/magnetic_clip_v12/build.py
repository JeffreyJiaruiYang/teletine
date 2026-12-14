"""Two dedicated battery cavities in the same exterior."""
from pathlib import Path
import runpy
from typing import NamedTuple
from zipfile import ZipFile
import cadquery as cq

OUT=Path(__file__).resolve().parent
v9=runpy.run_path(str(OUT.parent/"magnetic_clip_v9"/"build.py"))
base=v9["base"]

class MagneticMount(NamedTuple):
    centres: tuple
    bottom: float
    plate_height: float


MOUNT=MagneticMount(((12.7,15.5),(30.7,15.5)),.20,3.80)

def extend_floor_relief(tray):
    floor=base["FLOOR"]
    # Taper the relief away from the USB wall, following the marked area.
    cutter=(cq.Workplane("XY",origin=(0,0,floor-.40))
            .polyline([(10.6,2.05),(22.2,2.05),(22.2,14.2),(17.7,12.0),(10.6,4.4)])
            .close().extrude(3.2).edges("|Z").fillet(.50).edges("<Z").fillet(.14).val())
    for x,y in MOUNT.centres:
        cutter=cutter.cut(base["disk"](x,y,11.5,floor-.5,7))
    tray=tray.cut(cutter).clean()
    # Check the floor inside the marking and across the old compartment boundary.
    for x,y in ((13,3.5),(17,6),(19,9),(20.7,8),(21.5,8)):
        assert tray.isInside((x,y,floor-.41)) and not tray.isInside((x,y,floor-.39))
    return tray

def deepen_battery_channel(tray,length):
    floor=base["FLOOR"]
    def groove(x0,x1,y0,y1):
        return (cq.Workplane("XY",origin=((x0+x1)/2,(y0+y1)/2,floor-.80))
                .rect(x1-x0,y1-y0).extrude(.81).edges("|Z").fillet(.8)
                .edges("<Z").fillet(.18).val())
    # Widen the wired edge by 2 mm and carry a rounded branch under the flex
    # towards the middle of the battery. Leave solid ground for mounting tape.
    void=groove(20.85,26.65,2,1.8+length).fuse(
        groove(20.85,40.95,2,5.65),groove(22.5,32.5,5,11.5))
    for x,y in MOUNT.centres:
        void=void.cut(base["disk"](x,y,11.5,floor-1,floor+.1))
    tray=tray.cut(void).clean()
    for x,y in ((22,6),(31,8),(30,4)):
        assert tray.isInside((x,y,floor-.81)) and not tray.isInside((x,y,floor-.79))
    assert tray.isInside((34,20,floor-.01))
    return tray


def engrave(face,height,depth,xshift):
    """Ball-end grooves with a continuous flat face between strokes."""
    radius=.85
    z=height+radius-depth
    def point(x,y):
        return cq.Vector(x+xshift,y,z)
    def cap(p):
        return cq.Solid.makeSphere(radius,p,cq.Vector(1,0,0),angleDegrees1=-90,angleDegrees2=90)
    def stroke(points,curved=False):
        pts=[point(*p) for p in points]
        path=cq.Edge.makeBezier(pts) if curved else cq.Edge.makeLine(pts[0],pts[1])
        profile=cq.Wire.makeCircle(radius,pts[0],path.tangentAt(0))
        tube=cq.Solid.sweep(profile,[],path,True)
        return tube.fuse(cap(pts[0]),cap(pts[-1])).clean()

    # An outlined arrowhead, three upright ribs and a forked tail echo
    # the reference mark. Narrow outlines can bridge on the face-down lid.
    head=[(11.5,16),(16.1,20.1),(16.1,11.9),(11.5,16)]
    tail=[(29.9,16),(34.5,19.9),(34.5,12.1),(29.9,16)]
    segments=[(a,b) for icon in (head,tail) for a,b in zip(icon,icon[1:])]
    segments.append(((16.1,16),(29.9,16)))
    for x,half in ((19.7,2.7),(23.3,3.4),(26.9,2.7)):
        segments.append(((x,16-half),(x,16+half)))
    for segment in segments:
        face=face.cut(stroke(segment))
    # Parallel tide lines shift in length so each end falls under a
    # different part of the thumb. Control points describe cubic Beziers.
    waves=[
        [(11.5,23.1),(16.6,28),(22.3,19.1),(31.3,24.2)],
        [(18.6,26.2),(23.0,24.2),(27.4,24.9),(30.6,26.9)],
        [(14.5,8.6),(21.2,12.0),(26.5,4.2),(37.0,9.8)],
        [(23.2,5.9),(28.2,4.2),(32.2,5.3),(35.2,6.6)],
    ]
    for wave in waves:
        face=face.cut(stroke(wave,curved=True))
    return face.clean()


def dedicated(length,thickness):
    parts,solids,cell=v9["flat_front"](rounded_cell=True,
        cell_growth=(length-25,thickness-4),shell_growth=(2,1),align_mic=True,flat_seat=True,mount=MOUNT)
    parts["tray"]=deepen_battery_channel(extend_floor_relief(parts["tray"]),length)
    parts["lid"]=engrave(parts["lid"],10.4,.24,0)
    parts["clothing_plate"]=engrave(parts["clothing_plate"],3.8,.32,-2)
    switch=solids[25].BoundingBox()
    cx,cy=switch.center.x,switch.center.y
    tip_z=switch.zmax+.09
    tip=(cq.Workplane(obj=base["disk"](cx,cy,1.80,tip_z,8.02))
         .edges("<Z").chamfer(.10).val())
    key_top=parts["rst"].BoundingBox().zmax
    guide=(cq.Workplane(obj=base["disk"](cx,cy,2.62,8.40,key_top))
           .edges(">Z").fillet(.32).val())
    key=parts["rst"].fuse(tip,guide).clean()
    parts["rst"]=key
    for travel in (0,.09,.20,.35):
        pressed=key.translate((0,0,-travel))
        base["clear"](pressed,parts["lid"],"RST guide travel")
        base["clear"](pressed,solids[18],"RST to USB shell")
        for idx in (26,27,28,29):
            base["clear"](pressed,solids[idx],"RST to switch terminal")
    top=base["FLOOR"]+thickness
    # Gauge the ceiling and far-end wall away from the rounded edges.
    assert parts["lid"].isInside((32,20,top+.42))
    assert not parts["lid"].isInside((32,20,top+.38))
    assert parts["tray"].isInside((32,2+length+.27,4.3))
    assert not parts["tray"].isInside((32,2+length+.23,4.3))
    base["clear"](parts["lid"],base["box"](20.95,38.1,6.85,14.65,top,top+.8),"flex")
    tray,plate=parts["tray"],parts["clothing_plate"]
    assert abs(parts["lid"].BoundingBox().zmax-tray.BoundingBox().zmin-10.2)<1e-4
    assert abs(plate.BoundingBox().zlen-3.8)<1e-4
    for x,y in MOUNT.centres:
        for px,py in ((x,y),(43.4-x,y),(x,31-y),(43.4-x,31-y)):
            assert any(abs(px-a)+abs(py-b)<1e-6 for a,b in MOUNT.centres)
            for s,z in ((tray,1.4),(plate,.6)):
                assert s.isInside((px,py,z-.02)) and not s.isInside((px,py,z+.02))
    return parts,solids,cell


def export(length,thickness):
    tag=f"{length}x20x{thickness}"
    folder=OUT/tag
    folder.mkdir(exist_ok=True)
    (folder/"装配说明.md").write_text(f"""# Omi 磁吸外壳 · {length} × 20 × {thickness} mm 电池版

本包的主体、顶盖配套使用，电池轮廓直接成形于壳内。电池仓主体净尺寸 {length+.5:.1f} × 20.5 × {thickness+.4:.1f} mm。外壳 43.4 × 31.0 × 10.2 mm，尺寸不含按柱。背片厚 3.8 mm，打印床侧为靠衣料的薄皮面。电池尺寸按包胶后的成品计。

灰色打印 tray、lid、clothing_plate，橙色打印 rst，各一件，沿用 STL 朝向。USB 朝自己时，主板在左仓平底就位，电池在右。电池下用薄双面胶贴在槽外平面。保护板和排线对应凹槽深 0.80 mm，支路延伸至电池中部；顶盖内另有排线让位槽。盖面麦克风双孔沿两枚 LED 的纵向中线排列，两组孔中心距一致。把新版按柱从盖内装入，削平面朝 USB，试合盖并确认按键可回弹。

主体的两枚 Ø10 × 2 mm 磁铁从内部放入，用薄胶带封住。背片另装两枚，同层高和首层均为 0.20 mm 时，在 Z=2.80 mm 层完成后、第一层封顶前暂停。核对极性，确认两枚均已落座再续打。

磁铁孔组已居中，两孔中心距 18 mm。主壳内两枚朝衣料的一面同极，背片内两枚朝衣料的一面都取相反极。先用主壳试吸并标记方向，再封顶。保持两片的衣料面相对，背片平面内掉头 180° 也可对齐。两件须配套使用新版孔位。

RST 接触柱直径 1.80 mm，端面倒角后平面直径 1.60 mm。上部导向段直径 2.62 mm，适配原 V12 顶盖。若使用上一版居中磁吸 V12，单独更换 rst 即可。

鱼骨和潮纹均为圆底凹刻。顶盖纹深 0.24 mm，背片外侧纹深 0.32 mm，贴衣面平整。建议使用 0.4 mm 喷嘴、0.16 或 0.20 mm 层高，顶盖按 STL 默认朝向打印，切片预览确认浅槽清晰且孔内无支撑。底壳恢复完整圆角。若已打印带挂绳孔的底壳，获得无孔外观须重打底壳。

靠 USB 的主板仓底局部下沉 0.40 mm，与电池侧凹槽连通。主板的底部定位小柱、侧向挡点以及靠 RST 的顶盖压柱已去除。USB 开口和按柱按主板平放后的高度对齐，请配套使用本包的主体、顶盖和按柱。
""",encoding="utf8")
    version=f"v12-{tag}"
    base["main"](lambda: dedicated(length,thickness),folder,version)
    with ZipFile(folder/f"omi-clip-{version}-print.zip") as archive:
        assert set(archive.namelist())=={"tray.stl","lid.stl","rst.stl","clothing_plate.stl","装配说明.md"}
        assert archive.testzip() is None


if __name__=="__main__":
    export(25,4)
    export(27,5)


