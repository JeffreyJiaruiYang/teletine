"""把 design/icon/cat.png 变成 App 图标（安卓自适应图标）。

用法（在 D:\\MyProject\\omi 下）：
    python design/icon/make_icon.py                 # 米色底
    python design/icon/make_icon.py --bg F8D034     # 换底色（十六进制）
    python design/icon/make_icon.py --scale 0.55    # 猫的大小（每个像素多少 dp，默认 0.55）

cat.png：透明背景，一个像素就是图标上的一格。用任何像素画软件改都行，颜色随意，脚本照原样用。
改完再编译 App 就能看到新图标。
输出的是各分辨率的 PNG（mipmap-*/ic_launcher_foreground.png 等），不是矢量图：
矢量路径太多时桌面和通知栏都画不出来，App 会启动即崩。"""
import argparse
import sys
sys.stdout.reconfigure(encoding="utf-8")
import random
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
RES = HERE.parent.parent / 'app' / 'android' / 'app' / 'src' / 'main' / 'res'

ap = argparse.ArgumentParser()
ap.add_argument('--png', default=str(HERE / 'cat.png'))
ap.add_argument('--bg', default='EDE6D8')
ap.add_argument('--scale', type=float, default=0.55)
ap.add_argument('--no-grain', action='store_true')
a = ap.parse_args()

im = Image.open(a.png).convert('RGBA')
W, H = im.size
px = im.load()
SC = a.scale
OX, OY = (108 - W * SC) / 2 + 0.5, (108 - H * SC) / 2 + 1.5


# 安卓自适应图标：前景和单色都用 PNG（矢量图路径太多时，桌面和通知栏都渲染不了，App 会在启动时崩溃）
DENS = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
rnd = random.Random(3)
dots = [(rnd.uniform(14, 94), rnd.uniform(14, 94)) for _ in range(140)]
from PIL import ImageDraw
for name, k in DENS.items():
    n = int(108 * k)
    fg = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    if not a.no_grain:
        d = ImageDraw.Draw(fg)
        for x, y in dots:
            r = 0.3 * k
            d.ellipse((x * k - r, y * k - r, x * k + r, y * k + r), fill=(128, 106, 80, 34))
    cat = im.resize((max(1, round(W * SC * k)), max(1, round(H * SC * k))), Image.NEAREST)
    fg.alpha_composite(cat, (round(OX * k), round(OY * k)))
    out = RES / f'mipmap-{name}'
    out.mkdir(exist_ok=True)
    fg.save(out / 'ic_launcher_foreground.png')
    mono = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    alpha = cat.split()[3].point(lambda v: 255 if v >= 128 else 0)
    white = Image.new('RGBA', cat.size, (255, 255, 255, 255))
    mono.paste(white, (round(OX * k), round(OY * k)), alpha)
    mono.save(out / 'ic_launcher_monochrome.png')
    # 老系统（不认自适应图标）用的整张图标
    legacy = Image.new('RGBA', (int(48 * k), int(48 * k)), (0, 0, 0, 0))
    full = Image.new('RGBA', (n, n), tuple(int(a.bg.lstrip('#')[i:i + 2], 16) for i in (0, 2, 4)) + (255,))
    full.alpha_composite(fg)
    crop = full.crop((int(18 * k), int(18 * k), int(90 * k), int(90 * k))).resize(legacy.size, Image.LANCZOS)
    m = Image.new('L', legacy.size, 0)
    ImageDraw.Draw(m).ellipse((0, 0, legacy.size[0] - 1, legacy.size[1] - 1), fill=255)
    legacy.paste(crop, (0, 0), m)
    legacy.save(out / 'ic_launcher.png')

for f in ('ic_launcher_foreground.xml', 'ic_launcher_monochrome.xml'):
    (RES / 'drawable' / f).unlink(missing_ok=True)
(RES / 'mipmap-anydpi-v26' / 'ic_launcher.xml').write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
    '    <background android:drawable="@color/ic_launcher_background"/>\n'
    '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
    '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>\n'
    '</adaptive-icon>\n', encoding='utf-8')
runs = set(px[x, y][:3] for y in range(H) for x in range(W) if px[x, y][3] >= 128)   # 用到的颜色，只用来打印

(RES / 'values' / 'ic_launcher_background.xml').write_text(
    '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
    f'    <color name="ic_launcher_background">#{a.bg.lstrip("#").upper()}</color>\n</resources>\n', encoding='utf-8')

# 预览：圆形和圆角方形遮罩（桌面只露出中间 72dp）
s = 6
prev = Image.new('RGB', (72 * s * 2 + 40, 72 * s), (42, 42, 46))
for i, rad in enumerate((36 * s, 17 * s)):
    tile = Image.new('RGB', (72 * s, 72 * s), tuple(int(a.bg.lstrip('#')[k:k + 2], 16) for k in (0, 2, 4)))
    cat = im.resize((int(W * SC * s), int(H * SC * s)), Image.NEAREST)
    tile.paste(cat, (int((OX - 18) * s), int((OY - 18) * s)), cat)
    mask = Image.new('L', tile.size, 0)
    from PIL import ImageDraw
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, 72 * s - 1, 72 * s - 1), radius=rad, fill=255)
    prev.paste(tile, (i * (72 * s + 40), 0), mask)
prev.save(HERE / 'preview.png')
print(f'已生成图标（{W}x{H} 像素，{len(runs)} 种颜色），预览：{HERE / "preview.png"}')
