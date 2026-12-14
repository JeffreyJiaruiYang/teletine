"""Teletine 图标（照搭档试衣间的标志）：黄色圆角方块往左歪 9°，两只竖条眼睛。
输出安卓自适应图标的各分辨率 PNG（前景、单色、老系统用的整张图标）和底色。

用法（在 D:\\MyProject\\omi 下）：
    python design/icon/make_logo_icon.py
    python design/icon/make_logo_icon.py --bg DAEEE8 --face FFBE32
"""
import argparse
import sys
from pathlib import Path

from PIL import Image, ImageDraw

sys.stdout.reconfigure(encoding="utf-8")
HERE = Path(__file__).resolve().parent
RES = HERE.parent.parent / 'app' / 'android' / 'app' / 'src' / 'main' / 'res'

ap = argparse.ArgumentParser()
ap.add_argument('--bg', default='DAEEE8')     # 薄荷
ap.add_argument('--face', default='FFBE32')   # 小麦黄
ap.add_argument('--ink', default='212331')
ap.add_argument('--size', type=float, default=42)  # 方块边长（dp，画布 108）
a = ap.parse_args()


def rgb(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def draw_logo(px, mono=False):
    """在 px×px 的透明画布上画标志（坐标按 108dp 画布换算），4 倍超采样后缩小，边缘平滑。"""
    S = 4
    n = px * S
    k = n / 108
    img = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    # 方块（先画正的，再整体转 -9°；试衣间里是 38px 方块配 13px 圆角）
    side = a.size * k
    sq = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(sq)
    x0 = (n - side) / 2
    y0 = (n - side) / 2 + 1.5 * k
    face = (255, 255, 255, 255) if mono else rgb(a.face) + (255,)
    d.rounded_rectangle((x0, y0, x0 + side, y0 + side), radius=side * 13 / 38, fill=face)
    sq = sq.rotate(9, resample=Image.BICUBIC, center=(n / 2, n / 2 + 1.5 * k))  # PIL 正角度是逆时针 = 往左歪
    img.alpha_composite(sq)
    # 眼睛：竖条（宽 4、高 13、间距 9，按 38 的方块等比放大），保持竖直
    d = ImageDraw.Draw(img)
    u = side / 38
    ew, eh, gap = 4 * u, 13 * u, 9 * u
    cx, cy = n / 2 - 0.5 * u, n / 2 + 1.5 * k
    eye = (0, 0, 0, 0) if mono else rgb(a.ink) + (255,)
    for ex in (cx - gap / 2, cx + gap / 2):
        box = (ex - ew / 2, cy - eh / 2, ex + ew / 2, cy + eh / 2)
        if mono:  # 单色版：眼睛挖空
            m = Image.new('L', (n, n), 0)
            ImageDraw.Draw(m).rounded_rectangle(box, radius=ew / 2, fill=255)
            img.putalpha(Image.composite(Image.new('L', (n, n), 0), img.split()[3], m))
        else:
            d.rounded_rectangle(box, radius=ew / 2, fill=eye)
    return img.resize((px, px), Image.LANCZOS)


DENS = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
bg = rgb(a.bg)
for name, k in DENS.items():
    out = RES / f'mipmap-{name}'
    out.mkdir(exist_ok=True)
    n = int(108 * k)
    draw_logo(n).save(out / 'ic_launcher_foreground.png')
    draw_logo(n, mono=True).save(out / 'ic_launcher_monochrome.png')
    # 老系统用的整张圆形图标（只取中间 72dp 可见区）
    full = Image.new('RGBA', (n, n), bg + (255,))
    full.alpha_composite(draw_logo(n))
    crop = full.crop((int(18 * k), int(18 * k), int(90 * k), int(90 * k))).resize((int(48 * k), int(48 * k)), Image.LANCZOS)
    m = Image.new('L', crop.size, 0)
    ImageDraw.Draw(m).ellipse((0, 0, crop.size[0] - 1, crop.size[1] - 1), fill=255)
    legacy = Image.new('RGBA', crop.size, (0, 0, 0, 0))
    legacy.paste(crop, (0, 0), m)
    legacy.save(out / 'ic_launcher.png')
    # 记录提醒使用彩色位图，避免将自适应图标 XML 交给位图解码器。
    if name == 'xxxhdpi':
        large = RES / 'drawable-nodpi'
        large.mkdir(exist_ok=True)
        legacy.save(large / 'ic_teletine_notification_large.png')

(RES / 'values' / 'ic_launcher_background.xml').write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
    f'    <color name="ic_launcher_background">#{a.bg.upper()}</color>\n</resources>\n', encoding='utf-8')
(RES / 'mipmap-anydpi-v26' / 'ic_launcher.xml').write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
    '    <background android:drawable="@color/ic_launcher_background"/>\n'
    '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
    '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>\n'
    '</adaptive-icon>\n', encoding='utf-8')

# 通知栏小图标：白色剪影铺满 24dp（系统只用透明度，颜色由系统决定）。
# 直接用 App 图标的话，方块只占画布四成，在状态栏里显得很小。
def stat_icon(px):
    S = 4
    n = px * S
    img = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    side = n * 0.74                      # 转 9° 之后外框约占 0.85
    sq = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    x0 = (n - side) / 2
    ImageDraw.Draw(sq).rounded_rectangle((x0, x0, x0 + side, x0 + side), radius=side * 13 / 38, fill=(255, 255, 255, 255))
    img.alpha_composite(sq.rotate(9, resample=Image.BICUBIC))
    u = side / 38
    ew, eh, gap = 4.6 * u, 13.5 * u, 9.6 * u
    cx = cy = n / 2
    m = Image.new('L', (n, n), 0)
    d = ImageDraw.Draw(m)
    for ex in (cx - gap / 2, cx + gap / 2):
        d.rounded_rectangle((ex - ew / 2, cy - eh / 2, ex + ew / 2, cy + eh / 2), radius=ew / 2, fill=255)
    img.putalpha(Image.composite(Image.new('L', (n, n), 0), img.split()[3], m))   # 眼睛挖空
    return img.resize((px, px), Image.LANCZOS)


for name, k in DENS.items():
    out = RES / f'drawable-{name}'
    out.mkdir(exist_ok=True)
    stat_icon(int(24 * k)).save(out / 'ic_stat_teletine.png')

# 预览：圆形和圆角方形遮罩
s = 6
prev = Image.new('RGB', (72 * s * 2 + 40, 72 * s), (42, 42, 46))
fg = draw_logo(108 * s)
for i, rad in enumerate((36 * s, 17 * s)):
    tile = Image.new('RGBA', (108 * s, 108 * s), bg + (255,))
    tile.alpha_composite(fg)
    tile = tile.crop((18 * s, 18 * s, 90 * s, 90 * s))
    m = Image.new('L', tile.size, 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, 72 * s - 1, 72 * s - 1), radius=rad, fill=255)
    prev.paste(tile, (i * (72 * s + 40), 0), m)
prev.save(HERE / 'preview.png')
print('已生成图标，预览：', HERE / 'preview.png')
