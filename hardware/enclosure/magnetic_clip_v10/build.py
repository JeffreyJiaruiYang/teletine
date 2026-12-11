"""Softened battery cavity and protection-board recess on the V9 case."""
from pathlib import Path
import runpy

OUT=Path(__file__).resolve().parent
v9=runpy.run_path(str(OUT.parent/"magnetic_clip_v9"/"build.py"))

if __name__=="__main__":
    v9["base"]["main"](lambda: v9["flat_front"](rounded_cell=True),OUT,"v10")
