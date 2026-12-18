"""按 assets/model_manifest.json 从官方来源下载模型、逐个核对 SHA-256，可选推送到手机。

只用 Python 标准库。用法（在 app 目录下）：
    python tools/fetch_models.py                 # 下载并校验到 build/models/
    python tools/fetch_models.py --push          # 下载、校验，再 adb 推到手机
    python tools/fetch_models.py --push --pkg com.coilfish.otolith_ring.v2
    python tools/fetch_models.py --verify-only   # 只校验 build/models/ 里已有的文件

推送的位置是 app 的「中转目录」Android/data/<包名>/files/models/；app 启动时会再按清单
核对一次，通过后挪进 app 私有目录才加载，对不上的直接删掉。
只处理 delivery 为 push 的模型；bundled 的（GTCRN、CED）随 APK 打包，这里只做核对。
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
MANIFEST = APP / "assets" / "model_manifest.json"
OUT = APP / "build" / "models"
ALLOWED_PREFIX = "https://github.com/k2-fsa/sherpa-onnx/releases/download/"


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url: str, dest: Path) -> None:
    if not url.startswith(ALLOWED_PREFIX):
        sys.exit(f"[拒绝] 不是官方来源：{url}")
    print(f"  下载 {url}")
    tmp = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "teletine-fetch-models"})
    with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        got, last = 0, 0.0
        for chunk in iter(lambda: r.read(1 << 20), b""):
            f.write(chunk)
            got += len(chunk)
            if total and time.time() - last > 1:
                last = time.time()
                print(f"\r    {got * 100 // total:3d}%  {got >> 20} / {total >> 20} MB", end="", flush=True)
    print()
    tmp.replace(dest)


def check(path: Path, m: dict) -> bool:
    if not path.exists():
        return False
    if path.stat().st_size != m["size"]:
        print(f"  [不对] {m['path']} 大小 {path.stat().st_size}，清单是 {m['size']}")
        return False
    got = sha256(path)
    if got != m["sha256"]:
        print(f"  [不对] {m['path']} 指纹 {got}，清单是 {m['sha256']}")
        return False
    return True


def fetch(models: list, cache: Path) -> None:
    archives: dict[str, Path] = {}
    for m in models:
        dest = OUT / m["path"]
        if check(dest, m):
            print(f"[已校验] {m['path']}")
            continue
        src = m["source"]
        dest.parent.mkdir(parents=True, exist_ok=True)
        if "member" not in src:
            download(src["url"], dest)
        else:
            arc = archives.get(src["url"])
            if arc is None:
                arc = cache / Path(src["url"]).name
                if not arc.exists():
                    download(src["url"], arc)
                if src.get("archive_sha256") and sha256(arc) != src["archive_sha256"]:
                    arc.unlink()
                    sys.exit(f"[失败] 压缩包指纹不对：{src['url']}")
                archives[src["url"]] = arc
            with tarfile.open(arc, "r:bz2") as t:
                f = t.extractfile(src["member"])
                if f is None:
                    sys.exit(f"[失败] 压缩包里没有 {src['member']}")
                with open(dest, "wb") as out:
                    shutil.copyfileobj(f, out, 1 << 20)
        if not check(dest, m):
            dest.unlink(missing_ok=True)
            sys.exit(f"[失败] {m['path']} 和清单对不上，已删除")
        print(f"[已校验] {m['path']}")


def adb_path() -> str:
    home = os.environ.get("ANDROID_HOME")
    if home and (Path(home) / "platform-tools" / "adb.exe").exists():
        return str(Path(home) / "platform-tools" / "adb.exe")
    return "adb"


def push(models: list, pkg: str) -> None:
    adb = adb_path()
    dest_root = f"/sdcard/Android/data/{pkg}/files/models"
    run = lambda *a: subprocess.run([adb, *a], check=True)
    # 先让 app 自己建出 Android/data 目录；adb 建的目录属于 shell，app 读不了
    subprocess.run([adb, "shell", "monkey", "-p", pkg, "-c", "android.intent.category.LAUNCHER", "1"],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(5)
    for m in models:
        remote = f"{dest_root}/{m['path']}"
        run("shell", "mkdir", "-p", remote.rsplit("/", 1)[0])
        print(f"[推送] {m['path']}")
        run("push", str(OUT / m["path"]), remote)
    run("shell", "chmod", "-R", "a+rwX", dest_root)
    run("shell", "am", "force-stop", pkg)
    print("推送完成。打开 Teletine，app 会先核对指纹，再把模型挪进私有目录。")


def main() -> None:
    # Windows 控制台默认不是 UTF-8，中文提示会报错
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--push", action="store_true", help="校验通过后用 adb 推到手机")
    ap.add_argument("--pkg", default="com.coilfish.otolith_ring")
    ap.add_argument("--verify-only", action="store_true")
    args = ap.parse_args()

    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    for m in manifest["models"]:
        if not m["source"]["url"].startswith(ALLOWED_PREFIX):
            sys.exit(f"[拒绝] 清单里有非官方来源：{m['id']}")
        if m["delivery"] == "bundled" and not check(APP / m["asset"], m):
            sys.exit(f"[失败] 打包进 APK 的 {m['asset']} 和清单对不上")
    pushed = [m for m in manifest["models"] if m["delivery"] == "push"]

    if args.verify_only:
        bad = [m["path"] for m in pushed if not check(OUT / m["path"], m)]
        print("全部通过" if not bad else f"没通过：{bad}")
        sys.exit(1 if bad else 0)

    with tempfile.TemporaryDirectory() as cache:
        fetch(pushed, Path(cache))
    if args.push:
        push(pushed, args.pkg)


if __name__ == "__main__":
    main()
