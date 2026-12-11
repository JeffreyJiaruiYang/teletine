"""omi 推牌 v1：横向布局（主板和电池并排）+ 背面磁吸推牌

坐标：X = 宽，Y = 长（+Y 半边放主板，-Y 半边放电池），Z = 厚（0 = 主体背面）
主板元件面朝正面，USB-C 朝 -X 侧壁。

零件：
  body   主体托盘：装主板和电池；底里嵌 4 颗磁铁（两对 = 推牌的两个定位点），都在电池底下
  lid    正面盖：同心圆角矩形年轮纹，圆心就是按键（悬臂片压住屏蔽罩中间的开关）；麦克风孔、复位针孔
  slider 推牌：2 颗磁铁沿宽度方向、中心距 18 mm（和 Teletoast 一样），只靠磁力吸住，可以整块拔下来当磁吸模块
磁铁：全部 Ø10×2 N52。主体 4 颗朝外同一极；推牌 2 颗朝里用相反的极（先拿两颗试吸）。
打印：body 背面朝下；lid 正面朝上（年轮在顶面）；slider 外表面朝下。
"""
import math
import cadquery as cq

# ============================================================
# PARAMETERS (mm)  —— 标「待量」的都要用卡尺核对
# ============================================================
board_w, board_l = 21.0, 17.8          # XIAO：21 沿 X（USB 在 -X 端），17.8 沿 Y
pcb_t = 1.2
board_top = 3.3                        # 元件面上最高处到 PCB 面：USB-C（待量）
switch_top = 4.6                       # 开关按钮头到 PCB 面（屏蔽罩 + 3×6×2.5 开关，待量）
batt_w, batt_l, batt_t = 25.0, 20.0, 4.0   # 电池（厚度待量）
gap_board_batt = 0.6
clear = 0.3

wall = 1.2
floor_t = 1.2
lid_t = 1.4
corner_r = 4.5

# 磁铁
mag_d, mag_t = 10.0, 2.0
mag_pocket_d, mag_pocket_t = 10.3, 2.2
mag_pitch = 18.0                       # 沿 X，和 Teletoast 一样
body_skin = 0.8                        # 主体磁铁到背面的塑料（越厚吸力越小，推起来越轻）
slider_skin = 0.6                      # 推牌磁铁到外表面的塑料
stroke = 11.0                          # 两个定位点之间的距离（要大于磁铁槽径 10.3，中间留隔墙）
mag_y_closed = -4.4                    # 「合上」时推牌磁铁的 Y（在电池那一半，磁铁座别顶到主板）
boss_ring = 0.6                        # 磁铁座外圈
batt_end_extra = 1.8                   # 电池那头多留的长度，放第二对磁铁

# 推牌
slider_gap = 0.3
slider_len = 30.0
rail_h, rail_t = 2.0, 1.0              # 两侧导边：沿主体侧面，只导向不卡扣

# 正面元件位置（相对主板中心；从正面看；USB 在 -X）——照片估计，待量
rst_xy = (-7.6, -6.0)
mic_xy = (8.4, 5.6)
switch_xy = (0.5, 0.0)                 # 开关在屏蔽罩正中间（原来放磁铁的地方）
rst_d, mic_d = 1.4, 1.0

# 年轮纹 + 按键
btn_r = 3.6                            # 年轮中心的按键片半径
btn_slot = 0.6                         # 按键片周围的 C 形缝宽
btn_hinge = 2.0                        # 留着连接的铰链宽
ring_pitch, ring_w, ring_depth = 1.8, 0.7, 0.45
ring_border = 1.6                      # 边缘留一圈光面
post_d, preload = 2.0, 0.3

# USB-C 开口
usb_open_w, usb_open_h = 9.6, 3.8

# ============================================================
# DERIVED
# ============================================================
in_w = max(board_w, batt_w) + 2 * clear
in_l = board_l + gap_board_batt + batt_l + 2 * clear + batt_end_extra
# 磁铁中心距 18、槽径 10.3：两颗最外侧离中心 14.15，外面还要留 1 mm 塑料 → 主体至少 30.3 宽
out_w = max(in_w + 2 * wall, mag_pitch + mag_pocket_d + 2 * 1.0)
out_l = in_l + 2 * wall
board_y0 = in_l / 2 - clear - board_l          # 主板靠 +Y 端
board_cx, board_cy = -in_w / 2 + clear + board_w / 2, board_y0 + board_l / 2
batt_y1 = -in_l / 2 + clear + batt_l
mag_top = body_skin + mag_t                    # 主体磁铁顶面（磁铁凸进腔体）
cav_top = max(floor_t + pcb_t + switch_top, mag_top + 0.2 + batt_t) + 0.2
body_h = cav_top
total_t = slider_gap + (mag_t + slider_skin) + body_h + lid_t
slider_t = mag_t + slider_skin
mag_xs = (-mag_pitch / 2, mag_pitch / 2)
body_mag_ys = (mag_y_closed, mag_y_closed - stroke)


def rbox(w, l, h, r, z0=0.0):
    return (cq.Workplane("XY").workplane(offset=z0).rect(w, l).extrude(h).edges("|Z").fillet(r))


def cyl(x, y, z0, r, h):
    return cq.Workplane("XY").workplane(offset=z0).center(x, y).circle(r).extrude(h)


def B(xy):                                     # 主板坐标 → 外壳坐标（从正面看 = 俯视）
    return board_cx + xy[0], board_cy + xy[1]


# ============================================================
# BODY
# ============================================================
# 先倒圆角（干净的外形上做），再挖腔体和磁铁槽
body = rbox(out_w, out_l, body_h, corner_r).faces("<Z").edges().fillet(0.8)
body = body.cut(rbox(in_w, in_l, body_h, corner_r - (out_w - in_w) / 2 if corner_r > (out_w - in_w) / 2 + 0.5 else 1.0, floor_t))
# 磁铁座：在电池底下凸起的圆台，从内侧放磁铁（靠墙那侧和侧壁连成一体）
for x in mag_xs:
    for y in body_mag_ys:
        body = body.union(cyl(x, y, floor_t - 0.01, mag_pocket_d / 2 + boss_ring, mag_top - floor_t + 0.01)
                          .intersect(rbox(out_w - 0.2, out_l - 0.2, body_h, corner_r)))
for x in mag_xs:
    for y in body_mag_ys:
        body = body.cut(cyl(x, y, body_skin, mag_pocket_d / 2, mag_pocket_t + 1))
# USB-C 开口（-X 侧壁，对着主板 USB 端）
usb_z = floor_t + pcb_t + board_top / 2
body = body.cut(cq.Workplane("XY").box(wall + 2, usb_open_w, usb_open_h)
                .edges("|X").fillet(usb_open_h / 2 - 0.01)
                .translate((-out_w / 2 + wall / 2, board_cy, usb_z)))

# ============================================================
# LID
# ============================================================
lip_t, lip_h, lip_fit = 0.8, 1.0, 0.15
lid = rbox(out_w, out_l, lid_t, corner_r, body_h)
lid = lid.faces(">Z").edges().fillet(0.8)
lw, ll = in_w - 2 * lip_fit, in_l - 2 * lip_fit
lid = lid.union(rbox(lw, ll, lip_h, corner_r - wall - lip_fit, body_h - lip_h)
                .cut(rbox(lw - 2 * lip_t, ll - 2 * lip_t, lip_h + 1, corner_r - wall - lip_fit - lip_t,
                          body_h - lip_h - 0.5)))

# 年轮：以按键为圆心的同心圆角矩形，一圈比一圈大，裁在光面边框以内
cx, cy = B(switch_xy)
zone = rbox(out_w - 2 * ring_border, out_l - 2 * ring_border, 5, max(0.5, corner_r - ring_border),
            body_h + lid_t - ring_depth)
rings = None
k = 0
while True:
    half_w = btn_r + btn_slot + 1.6 + k * ring_pitch     # 圆角矩形的半宽（往外扩）
    half_l = half_w * 1.25
    if half_w - ring_w > out_w and half_l - ring_w > out_l:
        break
    r_out = min(half_w, half_l) * 0.75
    outer = rbox(2 * half_w, 2 * half_l, 5, r_out, body_h + lid_t - ring_depth).translate((cx, cy, 0))
    inner = rbox(2 * (half_w - ring_w), 2 * (half_l - ring_w), 6, max(0.3, r_out - ring_w),
                 body_h + lid_t - ring_depth - 0.5).translate((cx, cy, 0))
    band = outer.cut(inner).intersect(zone)
    if band.val().isValid() and band.val().Volume() > 0:
        rings = band if rings is None else rings.union(band)
    k += 1
    if k > 30:
        break
lid = lid.cut(rings)

# 按键片：年轮中心的圆片，周围一道 C 形缝，留一段铰链；底下一根柱子顶开关
slot = (cyl(cx, cy, body_h - 1, btn_r + btn_slot, lid_t + 2)
        .cut(cyl(cx, cy, body_h - 2, btn_r, lid_t + 4))
        .cut(cq.Workplane("XY").box(btn_hinge, btn_r + btn_slot + 1, lid_t + 4)
             .translate((cx, cy + (btn_r + btn_slot + 1) / 2, body_h + lid_t / 2))))
lid = lid.cut(slot)
post_bottom = floor_t + pcb_t + switch_top + preload
lid = lid.union(cyl(cx, cy, post_bottom, post_d / 2, body_h - post_bottom + 0.01))
# 麦克风孔、复位针孔
for xy, d in ((mic_xy, mic_d), (rst_xy, rst_d)):
    x, y = B(xy)
    lid = lid.cut(cyl(x, y, body_h - 2, d / 2, lid_t + 3))

# ============================================================
# SLIDER（装配位置 = 合上）
# ============================================================
sz0 = -slider_gap - slider_t
sw = out_w + 2 * (rail_t + 0.3)
slider = rbox(sw, slider_len, slider_t, corner_r + rail_t, sz0).faces("<Z").edges().fillet(1.0)
# 两侧导边：沿主体侧面往上，只导向（顶端倒角，好套上去）
for sx in (-1, 1):
    rail = (cq.Workplane("XY").box(rail_t, slider_len - 2 * corner_r - 2, rail_h + slider_t / 2)
            .edges(">Z and |Y").chamfer(0.4)
            .translate((sx * (sw / 2 - rail_t / 2), 0, sz0 + slider_t / 2 + (rail_h + slider_t / 2) / 2)))
    slider = slider.union(rail)
# 推牌磁铁槽：从朝主体那面放进去，外表面留 slider_skin
slider_cy = mag_y_closed
slider = slider.translate((0, slider_cy, 0))
for x in mag_xs:
    slider = slider.cut(cyl(x, mag_y_closed, sz0 + slider_skin, mag_pocket_d / 2, mag_pocket_t + 1))

# ============================================================
# EXPORT
# ============================================================
opt = dict(tolerance=0.01, angularTolerance=0.1)
cq.exporters.export(body, "body.stl", **opt)
cq.exporters.export(lid.rotate((0, 0, 0), (1, 0, 0), 0).translate((0, 0, -body_h + lip_h)), "lid.stl", **opt)
cq.exporters.export(slider.rotate((0, 0, 0), (1, 0, 0), 0).translate((0, -slider_cy, -sz0)), "slider.stl", **opt)
cq.exporters.export(body.union(lid).union(slider), "assembly.stl", **opt)
cq.exporters.export(body.union(lid).union(slider.translate((0, -stroke, 0))), "assembly_open.stl", **opt)
print(f"body {out_w:.1f} x {out_l:.1f} x {body_h:.1f}; total {total_t:.1f} mm; slider {sw:.1f} x {slider_len:.1f} x {slider_t:.1f}; "
      f"magnet gap {body_skin + slider_gap:.2f}; rings {k}")
