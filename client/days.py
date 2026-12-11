"""一整天的语音：按天读转写、按停顿分段、用本地 Qwen 给每段写标题和摘要、再写一篇「今天」。

转写存在 data/transcripts/日期.jsonl（client.py 写入，每行一句）。
摘要缓存在 data/days/日期.json；转写有新增时，只给新出现或变长的段重新写。
"""
import datetime as dt
import json
from pathlib import Path

import organizer

HERE = Path(__file__).resolve().parent
TR = HERE / "data" / "transcripts"
DAYS = HERE / "data" / "days"
GAP_MIN = 5                      # 两句之间安静超过 5 分钟，就切成新的一段对话
MAX_SEG_MIN = 30                 # 一直有声音（比如开着视频）时，最长 30 分钟也切一段


def rows(date):
    f = TR / f"{date}.jsonl"
    if not f.exists():
        return []
    return [json.loads(x) for x in f.read_text(encoding="utf-8").splitlines() if x.strip()]


def _sec(t):
    h, m, s = (int(x) for x in t.split(":"))
    return h * 3600 + m * 60 + s


def segments(date):
    """把一天的转写按停顿切成一段段对话。每段：起止时间、句子列表、id（起始时间）。"""
    segs, cur, last = [], [], None
    for r in rows(date):
        if r.get("drop"):                      # 幻听、被丢掉的句子不算进对话
            continue
        t = _sec(r["time"])
        if cur and last is not None and (t - last > GAP_MIN * 60 or t - _sec(cur[0]["time"]) > MAX_SEG_MIN * 60):
            segs.append(cur)
            cur = []
        cur.append(r)
        last = t
    if cur:
        segs.append(cur)
    return [{"id": s[0]["time"], "start": s[0]["time"], "end": s[-1]["time"], "lines": s} for s in segs]


def load_cache(date):
    f = DAYS / f"{date}.json"
    return json.loads(f.read_text(encoding="utf-8")) if f.exists() else {"segments": {}, "today": None}


def save_cache(date, c):
    DAYS.mkdir(parents=True, exist_ok=True)
    (DAYS / f"{date}.json").write_text(json.dumps(c, ensure_ascii=False, indent=1), encoding="utf-8")


def day(date):
    """给网页用：分好的段 + 已有的摘要 + 「今天」。"""
    c = load_cache(date)
    segs = segments(date)
    for s in segs:
        cached = c["segments"].get(s["id"])
        s["summary"] = cached if cached and cached.get("n") == len(s["lines"]) else None
    return {"date": date, "segments": segs, "today": c.get("today"),
            "stale": any(s["summary"] is None for s in segs)}


SEG_PROMPT = """下面是一段语音转写（带时间，可能有错别字；「[别人]」开头的是别人说的）。
用中文写：title = 不超过 16 个字的标题，概括在聊什么 / 做什么；summary = 一两句话的摘要。
内容太零碎、只是测试或闲聊没有信息的，title 写「零碎对话」，summary 写一句话说明大概。
/no_think

{text}"""

DAY_PROMPT = """下面是用户 {date} 这一天的语音对话摘要，以及这天完成的任务和记下的事。
用第一人称写一小段今天的日记（50～150 字）。规则：
- 只写有信息的事：做了什么、聊了什么、完成了什么。标题是「零碎对话」的段直接忽略
- 像是视频、歌曲、电视里的内容（台词、歌词、新闻片段）不是用户的经历，不要写
- 不评价情绪和状态（不要写「情绪起伏」「发泄」「随波逐流」「没干啥」这类话），不猜测言外之意
- 不编造没提到的事；这天确实没什么可写，就写一句平实的话，比如「今天主要在测试设备，没有特别的事。」
/no_think

对话：
{segs}

完成的任务和记录：
{items}"""


async def summarize(date, base_url, model):
    """给还没摘要（或有新句子）的段写标题和摘要，再写一篇「今天」。返回 day(date)。"""
    c = load_cache(date)
    segs = segments(date)
    for s in segs:
        old = c["segments"].get(s["id"])
        if old and old.get("n") == len(s["lines"]):
            continue
        text = "\n".join(f"{r['time']} {'' if r.get('me', True) else '[别人] '}{r['text']}" for r in s["lines"])
        r = await organizer.ask(base_url, model, SEG_PROMPT.format(text=text[-6000:]), {
            "type": "object", "properties": {"title": {"type": "string"}, "summary": {"type": "string"}},
            "required": ["title", "summary"]})
        c["segments"][s["id"]] = {"title": r["title"], "summary": r["summary"], "n": len(s["lines"])}
        save_cache(date, c)
    items = [i for i in organizer.load()
             if (i.get("time") or i.get("done_at") or "").startswith(date) or date in i.get("done_dates", [])]
    seg_txt = "\n".join(f"{s['start']}–{s['end']} {c['segments'][s['id']]['title']}：{c['segments'][s['id']]['summary']}"
                        for s in segs) or "（无）"
    item_txt = "\n".join(f"- {i['text']}" for i in items) or "（无）"
    r = await organizer.ask(base_url, model, DAY_PROMPT.format(date=date, segs=seg_txt, items=item_txt),
                            {"type": "object", "properties": {"diary": {"type": "string"}}, "required": ["diary"]})
    c["today"] = {"text": r["diary"], "at": dt.datetime.now().strftime("%Y-%m-%d %H:%M")}
    save_cache(date, c)
    return day(date)


def prune(keep_days):
    """保留期限：keep_days > 0 时，删掉更早的转写原文（摘要和「今天」保留）。0 = 永久保留（默认）。"""
    if keep_days <= 0 or not TR.exists():
        return 0
    cut = (dt.date.today() - dt.timedelta(days=keep_days)).isoformat()
    n = 0
    for f in TR.glob("*.jsonl"):
        if f.stem < cut:
            f.unlink()
            n += 1
    return n
