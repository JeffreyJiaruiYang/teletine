"""Two symmetric mic apertures on the V6 enclosure."""
from pathlib import Path
import runpy

OUT=Path(__file__).resolve().parent
v6=runpy.run_path(str(OUT.parent/"magnetic_clip_v6"/"build.py"))

if __name__=="__main__":
    v6["base"]["main"](lambda: v6["revised_parts"](two_holes=True),OUT,"v7")
