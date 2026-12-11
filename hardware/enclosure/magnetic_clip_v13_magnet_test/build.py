"""Omi magnetic fidget-slider enclosure v13 — Full XY-centered smooth-slide magnet feel test (pitch = 13.5 mm).

Magnet pair treated as a whole centered at (21.70, 15.50):
  Left magnet:  (14.95, 15.50)
  Right magnet: (28.45, 15.50)
  Center-to-center pitch: 13.5 mm (edge-to-edge magnet gap 3.5 mm; 3.20 mm solid PLA wall between Ø10.3 pockets).
  Skin setup: tray bottom 1.20 mm + clothing_plate bottom 0.40 mm (easy knife-cut recovery!) = 1.60 mm total gap.

Why 13.5 mm at 1.60 mm total gap (exact N52 Ø10x2 mm surface-charge integration):
  - At 18.0 mm, axial clamping turns NEGATIVE (-2.62 N) at slide midpoint -> plates want to lift off/pop apart.
  - At 13.5 mm, axial clamping stays solidly POSITIVE (+0.54 N min) across the entire slide (zero lift-off!),
    peak breakout drops 12.5% (6.32 -> 5.53 N), 360° spin torque drops 26% (55.0 -> 40.7 N·mm),
    overhang drops from 41.5% to 31.1%, while retaining a crisp 2.54 N 1-step tactile snap.
"""
from pathlib import Path
import runpy

OUT = Path(__file__).resolve().parent
v13 = runpy.run_path(str(OUT.parent / "magnetic_clip_v13" / "build.py"))

CENTRES = ((14.95, 15.50), (28.45, 15.50))
EXTRA_NOTE = (
    "（**左右+远近完全居中顺滑手感版，中心距 13.5 mm**：基于总隔距 `1.60 mm`（主壳 `1.20` + 背片易拆薄皮 `0.40`）"
    "的 N52 Ø10×2 mm 精确磁力积分，18 mm 宽距在中段会产生 `-2.62 N` 斥力导致「发飘/欲掀开」；"
    "收紧至 `13.5 mm` 后全程保持 `+0.54 N` 以上正吸力完全不发飘、推开阻力降 12.5%、360° 旋转扭矩降 26%、"
    "推开一档悬挑仅 31.1% 且保留 `2.54 N` 清脆段落感，两孔间保留 `3.20 mm` 实心壁与 `2.00 mm` 中央走线槽。）"
)

if __name__ == "__main__":
    # Remove old 14mm zips if present so folder stays clean
    for old in OUT.rglob("*14mm*.zip"):
        old.unlink()
    v13["export_variant"](OUT, 25, 4, centres=CENTRES, x_centered=True, version_prefix="v13-centered-13.5mm", extra_note=EXTRA_NOTE)
    v13["export_variant"](OUT, 27, 5, centres=CENTRES, x_centered=True, version_prefix="v13-centered-13.5mm", extra_note=EXTRA_NOTE)
