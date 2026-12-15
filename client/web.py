"""本地网页：http://localhost:8765 。只有本机能访问。

GET /             页面 index.html
GET /ws           WebSocket：服务端推送 {"type": "status"|"level"|"text", ...}
GET /api/recs     录音列表
GET /recs/<文件>  录音文件
GET  /api/items              任务 / 记录 / 备忘
GET  /api/transcripts        今天的全部转写（?date=2026-12-09 看别的日子；默认最近 300 句，&all=1 全部）
GET  /api/day/<日期>         一整天：按停顿分段的对话 + 已有摘要 + 「今天」
POST /api/day/<日期>/summarize  让本地 Qwen 给每段写标题摘要、写「今天」
POST /api/items/<id>/done    勾选或取消
POST /api/items/<id>/delete  删除
POST /api/items/<id>/edit    编辑 {text, when, repeat, kind}，改之前的版本记进 history
POST /api/enroll             开始录入声纹（之后 25 秒的音频）
"""
import json
from pathlib import Path

from aiohttp import web

import organizer
import slide_sound

HERE = Path(__file__).resolve().parent
clients = set()
on_enroll = None
on_upload = None          # client.py 设置：手机上传的音频块 (名字, 内容) -> 是否新收到
llm = {"url": "http://localhost:1234/v1", "model": "qwen/qwen3-vl-4b"}   # client.py 启动时按参数覆盖          # client.py 设置：开始录入声纹的协程
on_slide_calib = None     # client.py 设置：推牌六轴+声音校准回调(action, secs)
on_unbind = None          # client.py 设置：解除 BLE 加密绑定回调
on_reconnect = None       # client.py 设置：解绑后重新扫描连接回调
last_status = {}


async def broadcast(msg: dict):
    if msg.get("type") == "status":
        last_status.update(msg)
    data = json.dumps(msg, ensure_ascii=False)
    for ws in list(clients):
        try:
            await ws.send_str(data)
        except Exception:
            clients.discard(ws)


async def ws_handler(request):
    ws = web.WebSocketResponse(heartbeat=20)
    await ws.prepare(request)
    clients.add(ws)
    if last_status:
        await ws.send_str(json.dumps(last_status, ensure_ascii=False))
    async for _ in ws:
        pass
    clients.discard(ws)
    return ws


async def recs(request):
    files = sorted((HERE / "recordings").glob("*.wav"), reverse=True)[:20]
    return web.json_response([{"name": f.name, "kb": f.stat().st_size // 1024,
                               "clicks": slide_sound.offsets(f.stem)} for f in files])


async def items(request):
    return web.json_response(organizer.load())


async def slide_days(request):
    return web.json_response(slide_sound.days())


async def slide_status(request):
    m = slide_sound.FusionModel.load()
    return web.json_response({
        "today": slide_sound.today_breakdown(),
        "days": slide_sound.days(),
        "model": {"active": m.active, "pos": m.pos_count, "neg": m.neg_count},
    })


async def slide_calibrate(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    body = await request.json()
    action = body.get("action", "")
    secs = float(body.get("secs", 15.0))
    if action == "reset":
        if on_slide_calib is not None:
            res = await on_slide_calib("reset", 0)
        else:
            slide_sound.FusionModel.load().reset()
            res = {"ok": True, "pos": 0, "neg": 0, "active": False}
        return web.json_response(res)
    if action not in ("pos", "neg"):
        return web.json_response({"error": "invalid action"}, status=400)
    if on_slide_calib is None:
        return web.json_response({"error": "设备未连接或未开启六轴 IMU"}, status=400)
    res = await on_slide_calib(action, secs)
    if "error" in res:
        return web.json_response(res, status=400)
    return web.json_response(res)


async def upload(request):
    """手机 App 上传先存后传的音频块（upload.py 里的 TLN1 格式）。?name= 是块的唯一名字，重传会被忽略。
    手机在局域网 / Tailscale 里访问，所以这个接口不限本机 Origin；只认 TLN1 格式。"""
    import re
    name = request.query.get("name", "")
    if not re.fullmatch(r"[A-Za-z0-9_.-]{6,80}", name):
        return web.json_response({"error": "name 不对"}, status=400)
    if on_upload is None:
        return web.json_response({"error": "转写没开"}, status=503)
    try:
        new = on_upload(name, await request.read())
    except ValueError as e:
        return web.json_response({"error": str(e)}, status=400)
    return web.json_response({"ok": True, "new": new})


async def day_view(request):
    import days
    return web.json_response(days.day(request.match_info["date"]))


async def day_summarize(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    import days
    try:
        return web.json_response(await days.summarize(request.match_info["date"], llm["url"], llm["model"]))
    except Exception as e:
        return web.json_response({"error": f"本地 Qwen 不可用：{e}"}, status=503)


async def transcripts(request):
    import datetime as dt
    f = HERE / "data" / "transcripts" / f"{request.query.get('date', dt.date.today())}.jsonl"
    rows = [json.loads(x) for x in f.read_text(encoding="utf-8").splitlines() if x.strip()] if f.exists() else []
    return web.json_response(rows if request.query.get("all") else rows[-300:])


async def item_action(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)            # 只接受本页面发来的修改
    iid, act = int(request.match_info["id"]), request.match_info["act"]
    all_items = organizer.load()
    if act == "delete":
        all_items = [i for i in all_items if i["id"] != iid]
    else:
        all_items = organizer.toggle_done(all_items, iid)   # 勾选任务会同时写一条记录
    organizer.save(all_items)
    return web.json_response(all_items)


async def item_edit(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    all_items = organizer.edit(organizer.load(), int(request.match_info["id"]), await request.json())
    organizer.save(all_items)
    return web.json_response(all_items)


async def enroll(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    if on_enroll is None:
        return web.json_response({"error": "转写没开（--no-asr）"}, status=400)
    import asyncio
    asyncio.create_task(on_enroll())
    return web.json_response({"ok": True})


async def ble_unbind(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    if on_unbind is None:
        return web.json_response({"error": "客户端未就绪"}, status=503)
    res = await on_unbind()
    return web.json_response(res, status=200 if res.get("ok") else 400)


async def ble_reconnect(request):
    if request.headers.get("Origin") not in (None, f"http://{request.host}"):
        return web.Response(status=403)
    if on_reconnect is None:
        return web.json_response({"error": "客户端未就绪"}, status=503)
    return web.json_response(await on_reconnect())


def phone_token():
    """局域网访问口令：第一次用时随机生成，存在 data/phone_token.txt；手机 App 设置里填它。"""
    import secrets
    f = HERE / "data" / "phone_token.txt"
    if not f.exists():
        f.parent.mkdir(exist_ok=True)
        f.write_text(secrets.token_urlsafe(18), encoding="utf-8")
    return f.read_text(encoding="utf-8").strip()


def lan_guard(token):
    """本机访问照常；局域网来的请求必须带口令（请求头 X-Teletine-Token、?token= 或 cookie），
    带对了顺手写个 cookie，手机 WebView 之后的请求就不用每次带。"""
    @web.middleware
    async def guard(request, handler):
        if request.remote in ("127.0.0.1", "::1"):
            return await handler(request)
        got = (request.headers.get("X-Teletine-Token") or request.query.get("token")
               or request.cookies.get("teletine_token"))
        if got != token:
            return web.Response(status=401, text="need token")
        resp = await handler(request)
        if request.cookies.get("teletine_token") != token:
            resp.set_cookie("teletine_token", token, httponly=True, samesite="Strict", max_age=3600 * 24 * 365)
        return resp
    return guard


async def start(port=8765, lan=False):
    app = web.Application(middlewares=[lan_guard(phone_token())] if lan else [], client_max_size=32 * 1024 * 1024)
    app.router.add_get("/", lambda r: web.FileResponse(HERE / "index.html"))
    app.router.add_get("/ws", ws_handler)
    app.router.add_get("/api/recs", recs)
    app.router.add_get("/api/items", items)
    app.router.add_get("/api/slide-days", slide_days)
    app.router.add_get("/api/slide/status", slide_status)
    app.router.add_post("/api/slide/calibrate", slide_calibrate)
    app.router.add_get("/api/transcripts", transcripts)
    app.router.add_post("/api/upload", upload)
    app.router.add_get(r"/api/day/{date:\d{4}-\d{2}-\d{2}}", day_view)
    app.router.add_post(r"/api/day/{date:\d{4}-\d{2}-\d{2}}/summarize", day_summarize)
    app.router.add_post("/api/enroll", enroll)
    app.router.add_post("/api/ble/unbind", ble_unbind)
    app.router.add_post("/api/ble/reconnect", ble_reconnect)
    app.router.add_post(r"/api/items/{id:\d+}/{act:done|delete}", item_action)
    app.router.add_post(r"/api/items/{id:\d+}/edit", item_edit)
    (HERE / "recordings").mkdir(exist_ok=True)
    app.router.add_static("/recs/", HERE / "recordings")
    app.router.add_static("/static/", HERE / "static")
    runner = web.AppRunner(app)
    await runner.setup()
    await web.TCPSite(runner, "0.0.0.0" if lan else "127.0.0.1", port).start()
    print(f"[网页] http://localhost:{port}")
    if lan:
        import socket
        ip = socket.gethostbyname(socket.gethostname())
        print(f"[网页] 局域网已开放：手机 App 填 http://{ip}:{port}  口令 {phone_token()}（在 data/phone_token.txt）")
