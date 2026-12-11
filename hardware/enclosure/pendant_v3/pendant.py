"""年轮吊坠 v3：薄壁 + 燕尾滑盖 + 主板支撑定位（无纹理，先调尺寸）

从正面到背面：正面底壳(打印时贴床) → XIAO（元件面朝正面，USB-C 贴底）→ 电池 → 滑盖
- 滑盖从顶端（挂绳环那头）沿燕尾槽滑进去，末端有一个小卡点卡进顶墙
- 主板：USB-C 一端压在底上，另一端两个角柱托住 PCB（同样 3.3 高）→ 不再翘
        两侧导向筋限制左右，角柱背后的挡块限制前后
打印：底壳正面朝下；滑盖外表面朝下；PLA 0.2 层高，无支撑。
"""
import cadquery as cq

# ============================================================
# PARAMETERS (mm)
# ============================================================
batt_w, batt_l, batt_t = 20.0, 25.0, 4.5      # 用户估计
board_w, board_l = 17.8, 21.0                 # XIAO nRF52840 Sense
board_pcb_t = 1.2
usb_h = 3.3                                   # USB-C 高出 PCB 元件面（最高元件）
tape_t = 0.2

clear = 0.3            # 电池四周
wall = 1.0             # 侧壁（原 1.2）
floor_t = 0.8          # 正面（按钮悬臂要这个厚度）
corner_r = 2.5

# 燕尾滑盖
lid_t = 0.8
dove_in = 0.45         # 燕尾翼伸进侧墙的深度（墙在最薄处剩 wall-dove_in）
slide_fit = 0.12       # 滑动间隙（每边）
detent_h, detent_w = 0.25, 0.6   # 盖子末端的小卡点

loop_w, loop_out, loop_h, loop_hole_d = 7.0, 4.0, 3.0, 2.4
usb_open_w, usb_open_h = 10.0, 4.0

# 元件位置（相对板中心；从正面看；USB 朝 -Y）—— 按照片估计，需实物核对
rst_xy = (-5.5, -8.5)
led_xy = (5.5, -8.5)
mic_xy = (6.0, 8.5)
led_d, mic_d = 1.2, 1.0
rst_top_h = 0.6        # 复位键顶面高出 PCB

# 悬臂按钮
btn_w, btn_l, btn_slot, btn_preload, btn_post_d = 4.0, 5.5, 0.5, 0.3, 1.6

# 主板定位
post = 1.0             # 角柱边长（托 PCB 角）
stop_t = 1.0           # 角柱背后的挡块厚度
rib_len, rib_fit = 4.0, 0.15

# ============================================================
# DERIVED
# ============================================================
cav_w = max(batt_w, board_w) + 2 * clear
cav_l = max(batt_l, board_l) + 2 * clear
pcb_z0 = floor_t + usb_h                 # PCB 元件面
pcb_z1 = pcb_z0 + board_pcb_t
batt_z0 = pcb_z1 + tape_t
lid_z0 = batt_z0 + batt_t
tray_h = lid_z0 + lid_t                  # 盖子外表面和墙顶齐平
out_w, out_l = cav_w + 2 * wall, cav_l + 2 * wall
board_y0 = -cav_l / 2 + clear            # PCB 的 USB 端
board_y1 = board_y0 + board_l
board_cy = (board_y0 + board_y1) / 2
bx0, bx1 = -board_w / 2, board_w / 2

def rrect(w, l, h, r, z0=0.0):
    return (cq.Workplane("XY").workplane(offset=z0).rect(w, l).extrude(h).edges("|Z").fillet(r))

# ============================================================
# TRAY
# ============================================================
tray = rrect(out_w, out_l, tray_h, corner_r)
loop = (cq.Workplane("XY").center(0, out_l / 2 + loop_out / 2 - 1.0)
        .slot2D(loop_out * 2, loop_w, angle=90).extrude(loop_h)
        .faces(">Z").workplane().center(0, 1.0).hole(loop_hole_d))
tray = tray.union(loop).cut(rrect(cav_w, cav_l, tray_h, corner_r - wall, floor_t))

# 燕尾槽：截面是梯形，底宽（朝里）= cav_w + 2*dove_in，顶宽（外表面）= cav_w
def dovetail(extra, y0, y1, z0, h):
    wb, wt = cav_w + 2 * (dove_in + extra), cav_w + 2 * extra
    prof = (cq.Workplane("XZ", origin=(0, y1, 0))
            .polyline([(-wb / 2, z0), (wb / 2, z0), (wt / 2, z0 + h), (-wt / 2, z0 + h)]).close())
    return prof.extrude(y1 - y0)          # XZ 平面法向 -Y，从 y1 往 -Y 拉伸到 y0

# 槽的斜度和盖子一致（高度 lid_t+fit），再往上用直壁开到墙顶外面
groove = dovetail(slide_fit, -cav_l / 2 - 0.01, out_l / 2 + 1, lid_z0 - slide_fit, lid_t + slide_fit)
groove = groove.union(cq.Workplane("XY").box(cav_w + 2 * slide_fit, cav_l + out_l, 1.0, centered=(True, False, False))
                      .translate((0, -cav_l / 2 - 0.01, tray_h - 0.01)))
tray = tray.cut(groove)
# 顶墙上的卡点凹坑（横贯顶墙中间）
tray = tray.cut(cq.Workplane("XY").box(5.4, detent_w + 2 * detent_h + 0.2, detent_h + 0.1)
                .translate((0, cav_l / 2 + wall / 2, lid_z0 - (detent_h + 0.1) / 2 + 0.01)))

# USB-C 开口
tray = tray.cut(cq.Workplane("XY").box(usb_open_w, wall + 2, usb_open_h)
                .edges("|Y").fillet(usb_open_h / 2 - 0.01)
                .translate((0, -out_l / 2 + wall / 2, floor_t + usb_h / 2)))

# LED、麦克风孔
for (x, y), d in ((led_xy, led_d), (mic_xy, mic_d)):
    tray = tray.cut(cq.Workplane("XY").center(x, board_cy + y).circle(d / 2).extrude(floor_t + 0.1))

# 悬臂按钮（铰链在 +Y），内侧柱子顶到复位键
bx, by = rst_xy[0], board_cy + rst_xy[1]
y0 = by - 1.5
yc = y0 + btn_l / 2
u = (cq.Workplane("XY").center(bx, yc - btn_slot / 2).rect(btn_w + 2 * btn_slot, btn_l + btn_slot)
     .extrude(floor_t + 0.1)
     .cut(cq.Workplane("XY").center(bx, yc).rect(btn_w, btn_l + 0.02).extrude(floor_t + 0.2)))
tray = tray.cut(u)
post_h = usb_h - rst_top_h - btn_preload
tray = tray.union(cq.Workplane("XY").workplane(offset=floor_t - 0.01)
                  .center(bx, by).circle(btn_post_d / 2).extrude(post_h + 0.01))

# 主板：+Y 两角的托柱（高 = USB 高，PCB 落在上面）+ 背后挡块（到 PCB 顶面）
for sx in (-1, 1):
    cx = sx * (board_w / 2 - post / 2)
    tray = tray.union(cq.Workplane("XY").box(post, post, usb_h, centered=(True, True, False))
                      .translate((cx, board_y1 - post / 2, floor_t - 0.01)))
    tray = tray.union(cq.Workplane("XY").box(post + 0.6, stop_t, usb_h + board_pcb_t, centered=(True, True, False))
                      .translate((cx - sx * 0.3, board_y1 + rib_fit + stop_t / 2, floor_t - 0.01)))
# 两侧导向筋（从侧墙伸到板边，只到 PCB 顶面高度）
rib_d = (cav_w - board_w) / 2 - rib_fit
for sx in (-1, 1):
    tray = tray.union(cq.Workplane("XY").box(rib_d + 0.2, rib_len, pcb_z1 - floor_t, centered=(True, True, False))
                      .translate((sx * (cav_w / 2 - rib_d / 2 + 0.1), board_cy, floor_t - 0.01)))

# ============================================================
# LID（燕尾滑盖，装配位置；+Y 端跟外轮廓一起圆角）
# ============================================================
lid = (dovetail(0.0, -cav_l / 2 + slide_fit, out_l / 2, lid_z0, lid_t)
       .intersect(rrect(out_w, out_l, tray_h + 1, corner_r)))
# 末端卡点：盖子底面、正好落在顶墙中间的凹坑里，两头 45° 斜坡
bump = (cq.Workplane("YZ").polyline([(-detent_w / 2 - detent_h, 0), (detent_w / 2 + detent_h, 0),
                                     (detent_w / 2, -detent_h), (-detent_w / 2, -detent_h)]).close()
        .extrude(5.0).translate((-2.5, cav_l / 2 + wall / 2, lid_z0 + 0.01)))
lid = lid.union(bump)
# 指甲槽
lid = lid.cut(cq.Workplane("XY").box(6.0, 0.8, 0.35).translate((0, out_l / 2 - 1.2, tray_h - 0.17)))

lid_print = lid.rotate((0, 0, 0), (1, 0, 0), 180).translate((0, 0, tray_h))

# ============================================================
# EXPORT
# ============================================================
opt = dict(tolerance=0.01, angularTolerance=0.1)
cq.exporters.export(tray, "tray.stl", **opt)
cq.exporters.export(lid_print, "lid.stl", **opt)
cq.exporters.export(tray.union(lid), "assembly.stl", **opt)
print(f"outer {out_w:.1f} x {out_l:.1f} x {tray_h:.1f} mm; button post {post_h:.2f}; "
      f"thinnest side wall at groove {wall - dove_in - slide_fit:.2f}")
