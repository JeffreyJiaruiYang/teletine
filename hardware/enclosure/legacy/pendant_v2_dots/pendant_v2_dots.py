"""年轮吊坠 v2：Teletoast 同款 Bayer 网点 + 正面按钮

结构（从正面到背面）：正面底壳(打印时贴床, PEI 纹理) → XIAO（元件面朝正面）→ 电池 → 背盖
- 正面：复位键的悬臂按钮、LED 孔、麦克风孔
- 四周侧墙：规则 4×4 Bayer 网点，每 16 点外推 6 个，外推 0.10（照搬 remy_rear_develop_v3）
- 底部：USB-C 开口；顶部：挂绳环
打印：0.2 层高、首层 0.2；关掉 fuzzy skin 和圆弧拟合；修复网格选“不修复”。
"""
import math
import cadquery as cq
import numpy as np
import trimesh

# ============================================================
# PARAMETERS (mm)
# ============================================================
batt_w, batt_l, batt_t = 20.0, 25.0, 4.5      # 用户估计
board_w, board_l = 17.8, 21.0                 # XIAO nRF52840 Sense
board_pcb_t = 1.2
board_top_h = 3.3                             # 元件面最高（USB-C）
tape_t = 0.2

clear = 0.3
wall = 1.2
floor_t = 0.8          # 正面（贴床）
back_t = 1.2           # 背盖
corner_r = 3.0
front_gap = 0.2        # 元件和正面内壁之间

loop_w, loop_out, loop_h, loop_hole_d = 7.0, 4.0, 3.0, 2.4

usb_open_w, usb_open_h = 10.0, 4.2

# 元件位置（相对板中心；从正面看；USB 朝 -Y）—— 按照片估计，需实物核对
rst_xy = (-5.5, -8.5)
led_xy = (5.5, -8.5)
mic_xy = (6.0, 8.5)
led_d, mic_d = 1.2, 1.0
rst_top_h = 0.6        # 复位键顶面高出 PCB 的高度

# 悬臂按钮
btn_w, btn_l = 4.0, 5.5     # 按钮片
btn_slot = 0.5              # 切缝
btn_preload = 0.3           # 按钮柱和按键之间留的空隙
btn_post_d = 1.6

# Teletoast 网点
LAYER = 0.2
GRID = 0.3
LIGHT_H, LIGHT_LEVEL = 0.10, 6
DOT_IN = 0.5                # 网点伸进墙里多少（重叠闭合体，切片时合并）
BAYER = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]])

# ============================================================
# DERIVED
# ============================================================
cav_w = max(batt_w, board_w) + 2 * clear
cav_l = max(batt_l, board_l) + 2 * clear
cav_h = front_gap + board_top_h + board_pcb_t + tape_t + batt_t
out_w, out_l = cav_w + 2 * wall, cav_l + 2 * wall
tray_h = floor_t + cav_h
total_h = tray_h + back_t
board_cy = -cav_l / 2 + clear + board_l / 2
pcb_front_z = floor_t + front_gap + board_top_h      # PCB 元件面（朝下）所在高度
usb_z = floor_t + front_gap + board_top_h / 2

# ============================================================
# TRAY（正面朝下打印，Z=0 是正面）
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

usb_cut = (cq.Workplane("XY").box(usb_open_w, wall + 2, usb_open_h)
           .edges("|Y").fillet(usb_open_h / 2 - 0.01)
           .translate((0, -out_l / 2 + wall / 2, max(usb_z, floor_t + usb_open_h / 2))))
tray = tray.cut(usb_cut)

for (x, y), d in ((led_xy, led_d), (mic_xy, mic_d)):
    tray = tray.cut(cq.Workplane("XY").center(x, board_cy + y).circle(d / 2).extrude(floor_t + 0.1))

# 悬臂按钮：U 形切缝，铰链在 +Y 一端；按钮片中心对准复位键，内侧伸一根柱子
bx, by = rst_xy[0], board_cy + rst_xy[1]
btn_y0 = by - 1.5                        # 按钮片 -Y 端（离复位键 1.5）
btn_y1 = btn_y0 + btn_l                  # 铰链
u = (cq.Workplane("XY").center(bx, (btn_y0 + btn_y1) / 2 - btn_slot / 2)
     .rect(btn_w + 2 * btn_slot, btn_l + btn_slot).extrude(floor_t + 0.1)
     .cut(cq.Workplane("XY").center(bx, (btn_y0 + btn_y1) / 2)
          .rect(btn_w, btn_l + 0.02).extrude(floor_t + 0.2)))
tray = tray.cut(u)
post_h = pcb_front_z - rst_top_h - btn_preload - floor_t
tray = tray.union(cq.Workplane("XY").workplane(offset=floor_t - 0.01)
                  .center(bx, by).circle(btn_post_d / 2).extrude(post_h + 0.01))

# ============================================================
# BACK（背盖，内唇卡进底壳；USB 端不做内唇）
# ============================================================
lip_t, lip_h, lip_fit = 0.8, 1.2, 0.15
plate = (cq.Workplane("XY").box(out_w, out_l, back_t, centered=(True, True, False))
         .edges("|Z").fillet(corner_r))
lw, ll = cav_w - 2 * lip_fit, cav_l - 2 * lip_fit
lip = (cq.Workplane("XY").workplane(offset=-lip_h).rect(lw, ll).extrude(lip_h)
       .edges("|Z").fillet(corner_r - wall - lip_fit)
       .cut(cq.Workplane("XY").workplane(offset=-lip_h - 1)
            .rect(lw - 2 * lip_t, ll - 2 * lip_t).extrude(lip_h + 2)))
back = plate.union(lip)            # 装配坐标：z 0..back_t 的板，内唇向下

# ============================================================
# Teletoast 网点：沿圆角矩形外轮廓按弧长 0.3 取点，每层 0.2 一行
# ============================================================
def outline_samples():
    hw, hl, r = out_w / 2, out_l / 2, corner_r
    segs = []   # (length, fn(t)->(p, n))
    cxy = [(hw - r, hl - r), (-hw + r, hl - r), (-hw + r, -hl + r), (hw - r, -hl + r)]
    def line(p0, p1, n):
        L = math.dist(p0, p1)
        return L, lambda t: ((p0[0] + (p1[0] - p0[0]) * t / L, p0[1] + (p1[1] - p0[1]) * t / L), n)
    def arc(c, a0):
        L = r * math.pi / 2
        return L, lambda t: ((c[0] + r * math.cos(a0 + t / r), c[1] + r * math.sin(a0 + t / r)),
                             (math.cos(a0 + t / r), math.sin(a0 + t / r)))
    segs += [line((hw, -hl + r), (hw, hl - r), (1, 0)), arc(cxy[0], 0),
             line((hw - r, hl), (-hw + r, hl), (0, 1)), arc(cxy[1], math.pi / 2),
             line((-hw, hl - r), (-hw, -hl + r), (-1, 0)), arc(cxy[2], math.pi),
             line((-hw + r, -hl), (hw - r, -hl), (0, -1)), arc(cxy[3], 1.5 * math.pi)]
    out = []
    for L, f in segs:                       # 每段自己的网格，和 Teletoast 一样
        for k in range(int(L / GRID)):
            p, n = f((k + 0.5) * L / int(L / GRID))
            out.append((k, p, n, L / int(L / GRID)))
    return out

SAMPLES = outline_samples()

def dot_mesh(z_ranges, keep):
    """z_ranges: 列表 (z0, j)；keep(p, z) 返回是否允许放点。返回 trimesh。"""
    boxes = []
    for z0, j in z_ranges:
        for k, p, n, step in SAMPLES:
            if BAYER[j % 4, k % 4] >= LIGHT_LEVEL or not keep(p, z0 + LAYER / 2):
                continue
            ang = math.atan2(n[1], n[0])
            b = trimesh.creation.box(extents=(LIGHT_H + DOT_IN, step, LAYER))
            T = trimesh.transformations.rotation_matrix(ang, (0, 0, 1))
            off = (LIGHT_H - DOT_IN) / 2
            T[:3, 3] = (p[0] + n[0] * off, p[1] + n[1] * off, z0 + LAYER / 2)
            b.apply_transform(T)
            boxes.append(b)
    return trimesh.util.concatenate(boxes)

def keep_tray(p, z):
    x, y = p
    if y < -out_l / 2 + 0.5 and abs(x) < usb_open_w / 2 + 0.6:       # USB 开口一圈
        return False
    if y > out_l / 2 - 0.5 and abs(x) < loop_w / 2 + 0.6 and z < loop_h + 0.4:  # 挂绳环
        return False
    return True

n_tray = int(round(tray_h / LAYER))
tray_dots = dot_mesh([(j * LAYER, j) for j in range(2, n_tray)], keep_tray)     # 跳过第一层
# 背盖打印时背面朝下：在它自己的打印坐标里排层，跳过第一层
n_back = int(round(back_t / LAYER))
back_dots = dot_mesh([(j * LAYER, j) for j in range(1, n_back)], lambda p, z: True)

# ============================================================
# EXPORT
# ============================================================
def cq_mesh(shape, name):
    cq.exporters.export(shape, name, tolerance=0.01, angularTolerance=0.1)
    return trimesh.load(name)

tray_m = cq_mesh(tray, "_tray_body.stl")
back_print = back.rotate((0, 0, 0), (1, 0, 0), 180).translate((0, 0, back_t))
back_m = cq_mesh(back_print, "_back_body.stl")
# 背盖网点在打印坐标里生成；翻转是绕 X，所以 y 镜像，外轮廓对称不影响
trimesh.util.concatenate([tray_m, tray_dots]).export("tray.stl")
trimesh.util.concatenate([back_m, back_dots]).export("back.stl")

asm_back = trimesh.util.concatenate([back_m, back_dots])
asm_back.apply_transform(trimesh.transformations.rotation_matrix(math.pi, (1, 0, 0)))
asm_back.apply_translation((0, 0, tray_h + back_t))
trimesh.util.concatenate([tray_m, tray_dots, asm_back]).export("assembly.stl")

import os
for f in ("_tray_body.stl", "_back_body.stl"):
    os.remove(f)
print(f"outer {out_w:.1f} x {out_l:.1f} x {total_h:.1f} mm; button post {post_h:.2f} mm; "
      f"dots tray {len(tray_dots.faces)//12}, back {len(back_dots.faces)//12}")
