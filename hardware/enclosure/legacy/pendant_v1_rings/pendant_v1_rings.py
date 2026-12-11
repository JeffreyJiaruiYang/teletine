import cadquery as cq
import math, random

# ============================================================
# PARAMETERS (mm)
# ============================================================
# 电池：Garmin Vivoactive 3 替换电池（用户估计 20×25×4.5）
batt_w, batt_l, batt_t = 20.0, 25.0, 4.5
# Seeed XIAO nRF52840 Sense：21×17.8，USB-C 顶部最高约 3.3
board_w, board_l = 17.8, 21.0
board_pcb_t = 1.2
board_top_h = 3.3          # PCB 上表面以上最高元件（USB-C）
tape_t = 0.2               # 板和电池之间的胶带

clear = 0.3                # 内腔每边的间隙
wall = 1.2                 # 侧壁
floor_t = 0.8              # 底
lid_t = 1.2                # 盖板
corner_r = 3.0             # 外轮廓圆角

# 挂绳环（顶部，+Y）
loop_w, loop_out, loop_h, loop_hole_d = 7.0, 4.0, 3.0, 2.4

# ============================================================
# DERIVED
# ============================================================
cav_w = max(batt_w, board_w) + 2 * clear
cav_l = max(batt_l, board_l) + 2 * clear
cav_h = batt_t + tape_t + board_pcb_t + board_top_h
out_w = cav_w + 2 * wall
out_l = cav_l + 2 * wall
tray_h = floor_t + cav_h

# ============================================================
# MODEL  (打印方向：底朝下，Z=0 为打印床)
# ============================================================
outer = (cq.Workplane("XY").box(out_w, out_l, tray_h, centered=(True, True, False))
         .edges("|Z").fillet(corner_r))
inner = (cq.Workplane("XY").workplane(offset=floor_t)
         .box(cav_w, cav_l, cav_h + 1, centered=(True, True, False))
         .edges("|Z").fillet(corner_r - wall))
loop = (cq.Workplane("XY").center(0, out_l / 2 + loop_out / 2 - 1.0)
        .slot2D(loop_out * 2, loop_w, angle=90).extrude(loop_h)
        .faces(">Z").workplane().center(0, 1.0).hole(loop_hole_d))
tray = outer.union(loop).cut(inner)

# ---------------- USB-C 开口（-Y 底部） ----------------
pcb_top_z = floor_t + batt_t + tape_t + board_pcb_t
usb_open_w, usb_open_h = 10.0, 4.2      # 插座 8.94×3.26，留插头余量
usb_z = pcb_top_z + 1.6                 # 插座中心高度
usb_cut = (cq.Workplane("XY").box(usb_open_w, wall + 2, usb_open_h)
           .edges("|Y").fillet(usb_open_h / 2 - 0.01)
           .translate((0, -out_l / 2 + wall / 2, usb_z)))
tray = tray.cut(usb_cut)

# ---------------- 盖板：卡入的内唇 + 三个孔 + 年轮纹 ----------------
lip_t, lip_h, lip_fit = 0.8, 1.2, 0.15
usb_lip_gap = 12.0                      # USB-C 上方不做内唇
# 板子 USB 端贴着 -Y 内壁，板中心：
board_cy = -cav_l / 2 + clear + board_l / 2
# 孔位（相对板中心，USB 朝 -Y，从正面看）—— 按照片估计，需对实物核对
rst_xy = (5.5, -8.5)
led_xy = (-5.5, -8.5)
mic_xy = (-6.0, 8.5)
rst_d, led_d, mic_d = 1.6, 1.2, 1.0

ring_pitch, ring_w, ring_depth = 1.25, 0.45, 0.4
ring_center = (1.6, 2.4)                # 年轮心偏一点，更像真的树
random.seed(7)
harm = [(n, random.uniform(0, 2 * math.pi), random.uniform(0.02, 0.06) / n ** 0.5)
        for n in (2, 3, 5, 7)]

plate = (cq.Workplane("XY").box(out_w, out_l, lid_t, centered=(True, True, False))
         .edges("|Z").fillet(corner_r))
lip_o_w, lip_o_l = cav_w - 2 * lip_fit, cav_l - 2 * lip_fit
lip = (cq.Workplane("XY").workplane(offset=-lip_h)
       .rect(lip_o_w, lip_o_l).extrude(lip_h)
       .edges("|Z").fillet(corner_r - wall - lip_fit)
       .cut(cq.Workplane("XY").workplane(offset=-lip_h - 1)
            .rect(lip_o_w - 2 * lip_t, lip_o_l - 2 * lip_t).extrude(lip_h + 2))
       .cut(cq.Workplane("XY").workplane(offset=-lip_h - 1)
            .center(0, -lip_o_l / 2).rect(usb_lip_gap, 4).extrude(lip_h + 2)))
lid = plate.union(lip)

def ring_pts(r):
    pts = []
    for i in range(120):
        t = 2 * math.pi * i / 120
        k = 1 + sum(a * math.sin(n * t + p) for n, p, a in harm) * min(1, r / 6)
        pts.append((ring_center[0] + r * k * math.cos(t),
                    ring_center[1] + r * k * math.sin(t)))
    return pts

rings = None
r = 1.4
while r < 22:
    band = (cq.Workplane("XY").workplane(offset=lid_t - ring_depth)
            .polyline(ring_pts(r + ring_w / 2)).close().extrude(ring_depth + 1)
            .cut(cq.Workplane("XY").workplane(offset=lid_t - ring_depth - 1)
                 .polyline(ring_pts(r - ring_w / 2)).close().extrude(ring_depth + 3)))
    rings = band if rings is None else rings.union(band)
    r += ring_pitch
# 年轮只刻在内缩 ring_border 的区域里，边缘留一圈光面
ring_border = 1.2
ring_zone = (cq.Workplane("XY").workplane(offset=lid_t - ring_depth - 0.5)
             .rect(out_w - 2 * ring_border, out_l - 2 * ring_border).extrude(ring_depth + 2)
             .edges("|Z").fillet(corner_r - ring_border))
lid = lid.cut(rings.intersect(ring_zone))

for (x, y), d in ((rst_xy, rst_d), (led_xy, led_d), (mic_xy, mic_d)):
    lid = lid.cut(cq.Workplane("XY").workplane(offset=-lip_h - 1)
                  .center(x, board_cy + y).circle(d / 2).extrude(lid_t + lip_h + 2))

# 盖板打印方向：正面（年轮）朝下 → 绕 X 翻转
lid_print = lid.rotate((0, 0, 0), (1, 0, 0), 180).translate((0, 0, lid_t))

cq.exporters.export(tray, "tray.stl", tolerance=0.01, angularTolerance=0.1)
cq.exporters.export(lid_print, "lid.stl", tolerance=0.01, angularTolerance=0.1)
cq.exporters.export(tray.union(lid.translate((0, 0, tray_h))), "assembly.stl",
                    tolerance=0.01, angularTolerance=0.1)
print(f"outer {out_w:.1f} x {out_l:.1f} x {tray_h + lid_t:.1f} mm (cavity h {cav_h:.1f})")
