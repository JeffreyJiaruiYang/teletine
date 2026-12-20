"""Verify exported solids and layer heights, then package each active enclosure."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import re
import cadquery as cq
import numpy as np

ROOT = Path(__file__).resolve().parent
PLATE = "clothing_plate_A_loose.stl"


def heights(path, x, y):
    t = np.fromfile(path, dtype="3f4,(3,3)f4,u2", offset=84)["f1"].astype(float)
    p, q, r = t.transpose(1, 0, 2)
    u, v = q-p, r-p
    det = u[:, 0]*v[:, 1] - u[:, 1]*v[:, 0]
    with np.errstate(divide="ignore", invalid="ignore"):
        a = ((x-p[:, 0])*v[:, 1] - (y-p[:, 1])*v[:, 0])/det
        b = (u[:, 0]*(y-p[:, 1]) - u[:, 1]*(x-p[:, 0]))/det
        hit = (a >= 0) & (b >= 0) & (a+b <= 1)
        return np.unique((p[:, 2]+a*u[:, 2]+b*v[:, 2])[hit].round(4))


def release(folder, name, floor, body, steps, extras):
    d = ROOT/folder
    doc = d/"装配说明.md"
    ver = re.search(r"\bv?([1-9]\d*\.[1-9]\d*\.[1-9]\d*)\b", doc.read_text("utf8").splitlines()[0])[1]
    files = ["tray.stl", "lid.stl", "preview.png", doc.name, *extras, *steps]
    for step, count in steps.items():
        model = cq.importers.importStep(str(d/step)).val()
        assert model.isValid() and len(model.Solids()) == count, step
        whole = [s.BoundingBox() for s in model.Solids() if s.BoundingBox().xlen > 40]
        assert len(whole) == 2
        assert abs(max(b.zmax for b in whole)-min(b.zmin for b in whole)-body) < .001
    for x, y in [(3.80,4.50), (8.80,3.30), (3.80,20.60), (16.95,21.80)]:
        assert abs(heights(d/"tray.stl", x+.02, y+.03)[-1]-floor-1.4) < .001
        assert abs(heights(d/"tray.stl", x+.68, y+.03)[-1]-floor) < .001
    if PLATE in files:
        for x in (12.2,21.7,31.2):
            for y in (10.75,20.25):
                z=heights(d/PLATE,x+.01,y+.03)
                assert len(z)==4 and np.allclose(z[:3],[0,.4,2.8])
                if folder=="magnetic_clip":
                    assert 3.4<=z[-1]<=3.6
    if folder == "magnetic_clip":
        stack=cq.importers.importStep(str(d/"clip_with_plate.step")).val()
        assert stack.isValid() and len(stack.Solids())==3
        assert abs(stack.BoundingBox().zlen-14)<.001
        files.append("clip_with_plate.step")
        for x in (11.2,21.7,32.2):
            for y in (10.25,20.75):
                assert np.allclose(heights(d/"tray.stl",x+.01,y+.03),[0,.4,2.6,3.4 if x<21 else 3.6])
    path = d/f"{name}-{ver}.zip"
    with ZipFile(path,"w",ZIP_DEFLATED) as z:
        for f in files:
            z.write(d/f, f)
    with ZipFile(path) as z:
        assert z.testzip() is None
    print(path.name, body, "OK")


if __name__ == "__main__":
    release("taggie","Taggie",1.,8.,{"taggie.step":3},[])
    release("magnetic_debug","Magnetic-Debug",2.8,9.8,{"debug_A.step":3,"debug_B.step":3},
            ["midframe_A.stl","midframe_B.stl",PLATE])
    release("magnetic_clip","Magnetic-Clip",3.4,10.4,{"magnetic_clip.step":2},
            ["test_seal_4L_5L.stl",PLATE])
