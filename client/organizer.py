"""唤醒词 + 本地 LLM 整理：只保留「欧米欧米」之后的话，整理成三类，像自动记日记：

- task 任务：还没做的事。可以有时间（when），可以是周期的（repeat：daily / weekdays / weekly / monthly）
- log  记录：「我今天运动啦」这种已经做了的事。Qwen 会先找有没有对应的任务：
         一次性任务 → 归档为完成；周期任务 → 记下今天完成了（done_dates），任务继续留着
- memo 备忘：要记住的信息

LLM 用 LM Studio 的本地服务（OpenAI 兼容接口，默认 http://localhost:1234/v1）。
数据存在 data/items.json，只有这一个文件。旧格式的 todo / event 读取时自动变成 task。
"""
import datetime as dt
import json
import re
import shutil
from pathlib import Path

import aiohttp

HERE = Path(__file__).resolve().parent
DATA = HERE / "data" / "items.json"

KINDS = {"task": "任务", "log": "记录", "memo": "备忘"}   # 另有 pending = 待整理（LLM 不可用时先存原话）
REPEATS = {"daily": "每天", "weekdays": "工作日", "weekly": "每周", "monthly": "每月"}

# 唤醒词：转写常把「欧米」写成别的字，宽一点；匹配最后一次出现，取它后面的话
_ONE = r"(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)"
WAKE = re.compile(_ONE + r"[\s,，、.。!！]*" + _ONE, re.I)   # 必须连说两遍，随口提到一次「欧米」不算


WAKE_AT_START = re.compile(r"^[\s,，、.。!！]*" + _ONE, re.I)


def after_wake(text):
    """返回唤醒词后面的话；没有唤醒词返回 None。
    算唤醒：连说两遍「欧米」（任何位置，取最后一次之后），或者一句话以「欧米」开头
    （按停顿切句后，句首的「欧米」就是在叫它；Whisper 常把「欧米欧米」写成一个「欧米」）。
    句子中间随口提到一次「欧米」不算。"""
    last = None
    for m in WAKE.finditer(text):
        last = m
    if not last:
        last = WAKE_AT_START.match(text)
    if not last:
        return None
    return text[last.end():].lstrip(" ，,。.：:、！!？?")


# ---------------- 存储 ----------------
def load():
    if not DATA.exists():
        return []
    items = json.loads(DATA.read_text(encoding="utf-8"))
    if any(i["kind"] in ("todo", "event") for i in items):      # 旧格式：待办 / 日程 → 任务
        shutil.copy(DATA, DATA.with_suffix(".json.bak"))
        for i in items:
            if i["kind"] in ("todo", "event"):
                i.update(kind="task", repeat=None, done_dates=[])
        save(items)
    return items


def save(items):
    DATA.parent.mkdir(exist_ok=True)
    DATA.write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")


def next_id(items):
    return max((i["id"] for i in items), default=0) + 1


def today():
    return dt.date.today().isoformat()


def stamp():
    return dt.datetime.now().strftime("%Y-%m-%d %H:%M")


def period_dates(task):
    """周期任务在「本期」里已完成的日期：每天/工作日 = 今天，每周 = 最近 7 天，每月 = 本月。"""
    t, ds = dt.date.today(), task.get("done_dates", [])
    rep = task.get("repeat")
    if rep == "weekly":
        return [d for d in ds if (t - dt.date.fromisoformat(d)).days < 7]
    if rep == "monthly":
        return [d for d in ds if d[:7] == t.isoformat()[:7]]
    return [d for d in ds if d == t.isoformat()]


def done_now(task):
    return bool(period_dates(task)) if task.get("repeat") else bool(task.get("done"))


def complete(items, task, log_text=None, said=None, at=None):
    """把任务记为完成，并写一条记录（日记）。at = 用户说这句话的时间（补整理时用原来的时间）。"""
    at = at or stamp()
    if task.get("repeat"):
        if at[:10] not in task.setdefault("done_dates", []):
            task["done_dates"].append(at[:10])        # 记下每次完成的日期，可以算坚持了几天
    else:
        task.update(done=True, done_at=at)
    log = {"id": next_id(items), "kind": "log", "text": log_text or f"完成：{task['text']}",
           "time": at, "completes": task["id"], "said": [said] if said else []}
    items.append(log)
    return log


def edit(items, iid, changes):
    """网页上手动编辑一条：可以改文字、时间、周期、类型。改之前的版本记进 history（标「手动」）。"""
    it = next((i for i in items if i["id"] == iid), None)
    if not it:
        return items
    new = {}
    if str(changes.get("text", "")).strip():
        new["text"] = changes["text"].strip()
    if "when" in changes:
        new["when"] = changes["when"] or None
    if "repeat" in changes:
        new["repeat"] = changes["repeat"] if changes["repeat"] in REPEATS else None
    if changes.get("kind") in KINDS:
        new["kind"] = changes["kind"]
    if not any(it.get(k) != v for k, v in new.items()):
        return items                                       # 什么都没改
    it.setdefault("history", []).append(
        {k: it.get(k) for k in ("kind", "text", "when", "repeat") if it.get(k) is not None} | {"at": stamp(), "by": "手动"})
    it.update(new, updated=stamp())
    if it["kind"] == "task":                               # 改成任务时补齐任务需要的字段
        it.setdefault("done", False)
        it.setdefault("done_dates", [])
    if it["kind"] == "log":
        it.setdefault("time", it.get("created") or stamp())
    return items


def toggle_done(items, iid):
    """网页上勾选 / 取消勾选任务。"""
    task = next((i for i in items if i["id"] == iid and i["kind"] == "task"), None)
    if not task:
        return items
    if not done_now(task):
        complete(items, task)
        return items
    if task.get("repeat"):                                  # 撤销：去掉本期的完成和今天那条自动记录
        for d in period_dates(task):
            task["done_dates"].remove(d)
    else:
        task.update(done=False, done_at=None)
    return [i for i in items if not (i["kind"] == "log" and i.get("completes") == iid
                                     and i["time"].startswith(today()) and not i.get("said"))]


# ---------------- LLM ----------------
SCHEMA = {
    "type": "object",
    "properties": {
        "kind": {"type": "string", "enum": list(KINDS)},
        "text": {"type": "string"},
        "when": {"type": ["string", "null"]},
        "repeat": {"type": ["string", "null"], "enum": list(REPEATS) + [None]},
        "merge_into": {"type": ["integer", "null"]},
        "completes": {"type": ["integer", "null"]},
    },
    "required": ["kind", "text", "when", "repeat", "merge_into", "completes"],
}

PROMPT = """你是一个随身语音助手的整理员，帮用户自动记日记。用户对吊坠说了一句话（语音转写，可能有错别字）。
把它整理成一条，只输出 JSON：
- kind：
    task = 任务：还没做、要去做的事（含有时间的安排）
    log  = 记录：已经做了 / 发生了的事，比如「我今天运动啦」「刚开完会」「把手套买了」
    memo = 备忘：要记住的信息、想法，不是要做的事
- text：整理后的简洁中文，改正明显的转写错字，去掉口头语，不加原话没有的信息
- when：任务的时间，ISO 格式（如 2026-12-10T15:00），只有日期写日期；没有时间或不是任务写 null。现在是 {now}（{weekday}）
- repeat：任务的周期：daily 每天 / weekdays 工作日 / weekly 每周 / monthly 每月；一次性的任务、记录、备忘都写 null
    例：「每天跑步」→ task, repeat=daily；「每周一交周报」→ task, repeat=weekly, when=下一个周一的日期
- completes：kind=log 时，如果这件事完成了下面某条未完成任务，填那条任务的 id；否则 null
    例：已有「id=5 [task] 每天运动（每天）」，用户说「我今天运动啦」→ {{"kind":"log","text":"今天运动了","when":null,"repeat":null,"merge_into":null,"completes":5}}
    例：已有「id=1 [task] 买手套」，用户说「手套买好了」→ {{"kind":"log","text":"买好了手套","when":null,"repeat":null,"merge_into":null,"completes":1}}
- merge_into：如果是在补充、修改、改期、纠正下面某条同类记录（task / memo / log 都可以，尤其是「刚记的」），
    填它的 id，并在 text / when / repeat 里写合并后的完整最新内容（把原来的内容和新补充的都写进去）；新的事填 null
    例：刚记的「id=9 [memo] 我有一个想法」，用户接着说「就是用一堆 ESP32 组成一套」
        → {{"kind":"memo","text":"想法：用一堆 ESP32 组成一套","when":null,"repeat":null,"merge_into":9,"completes":null}}
    例：已有「id=2 [task] 明天下午三点和小王开会（2026-12-10T15:00）」，用户说「那个会改到四点」
        → {{"kind":"task","text":"明天下午四点和小王开会","when":"2026-12-10T16:00","repeat":null,"merge_into":2,"completes":null}}

未完成的任务和备忘，以及最近 15 分钟刚记下的（标「刚记的」，可以被补充或改正）：
{existing}

最近的对话（只用来理解前后文，比如「刚才那个想法」「上面说的」指什么；不要从里面另外提取条目）：
{context}

用户说的话：「{said}」
/no_think"""


def date_table(now):
    """小模型算日期常出错（实测 4B、8B 都把「明天」算成昨天），由代码算好对照表交给它查。"""
    wd = "一二三四五六日"
    d0 = now.date()
    names = ["今天", "明天", "后天", "大后天"]
    out = [f"{n}={(d0 + dt.timedelta(days=i)).isoformat()}（星期{wd[(d0 + dt.timedelta(days=i)).weekday()]}）"
           for i, n in enumerate(names)]
    monday = d0 - dt.timedelta(days=d0.weekday())
    for i in range(7):
        d = monday + dt.timedelta(days=i)
        if d > d0:
            out.append(f"本周{wd[i]}={d.isoformat()}")
    for i in range(7):
        out.append(f"下周{wd[i]}={(monday + dt.timedelta(days=7 + i)).isoformat()}")
    return f"星期{wd[d0.weekday()]}。日期对照表（直接查，不要自己算）：" + "，".join(out)


def describe(i):
    extra = [REPEATS[i["repeat"]]] if i.get("repeat") else []
    if i.get("when"):
        extra.append(i["when"])
    if i.get("repeat") and done_now(i):
        extra.append("本期已完成")
    return f"- id={i['id']} [{i['kind']}] {i['text']}" + (f"（{'，'.join(extra)}）" if extra else "")


def context_items(items, at):
    """给 Qwen 看的已有条目：未完成的任务和备忘 + 最近 15 分钟刚记下或刚改过的（任何类型）。"""
    cut = (dt.datetime.strptime(at, "%Y-%m-%d %H:%M") - dt.timedelta(minutes=15)).strftime("%Y-%m-%d %H:%M")
    fresh = lambda i: max(i.get("created", ""), i.get("time", ""), i.get("updated", "")) >= cut
    pick = [i for i in items if i["kind"] in KINDS
            and ((i["kind"] in ("task", "memo") and not i.get("done")) or fresh(i))][-40:]
    return "\n".join(describe(i) + ("（刚记的）" if fresh(i) else "") for i in pick) or "（无）"


async def ask(base_url, model, prompt, schema):
    body = {"model": model, "temperature": 0.1,
            "messages": [{"role": "user", "content": prompt}],
            "response_format": {"type": "json_schema", "json_schema": {"name": "out", "schema": schema}}}
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=120)) as s:
        async with s.post(f"{base_url}/chat/completions", json=body) as r:
            r.raise_for_status()
            out = (await r.json())["choices"][0]["message"]["content"]
    out = re.sub(r"<think>.*?</think>", "", out, flags=re.S).strip()
    return json.loads(out[out.find("{"): out.rfind("}") + 1])


MATCH_PROMPT = """用户刚记录了一件已经做完的事：「{log}」
下面是还没完成的任务。这件事是不是完成了其中某一条？（说法可以不同，比如「手套买好了」完成了「买手套」）
{tasks}
是就填那条的 id，都不是填 null。/no_think"""


async def match_task(log_text, items, base_url, model):
    """第二步：单独判断一条记录完成了哪条任务（4B 模型一次做太多判断时容易漏）。"""
    tasks = [i for i in items if i["kind"] == "task" and not done_now(i)]
    if not tasks:
        return None
    r = await ask(base_url, model, MATCH_PROMPT.format(log=log_text, tasks="\n".join(map(describe, tasks))),
                  {"type": "object", "properties": {"id": {"type": ["integer", "null"]}}, "required": ["id"]})
    return r.get("id") if any(t["id"] == r.get("id") for t in tasks) else None


async def classify(said, items, base_url, model, at=None, context=""):
    now = dt.datetime.strptime(at, "%Y-%m-%d %H:%M") if at else dt.datetime.now()
    body = {
        "model": model,
        "temperature": 0.2,
        "messages": [{"role": "user", "content": PROMPT.format(
            now=now.strftime("%Y-%m-%d %H:%M"), weekday=date_table(now),
            existing=context_items(items, at or stamp()), context=context or "（无）", said=said)}],
        "response_format": {"type": "json_schema", "json_schema": {"name": "item", "schema": SCHEMA}},
    }
    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=120)) as s:
        async with s.post(f"{base_url}/chat/completions", json=body) as r:
            r.raise_for_status()
            out = (await r.json())["choices"][0]["message"]["content"]
    out = re.sub(r"<think>.*?</think>", "", out, flags=re.S).strip()
    out = out[out.find("{"): out.rfind("}") + 1]
    return json.loads(out)


async def apply(items, r, said, at, base_url, model, source="wake"):
    """把 LLM 给出的一条提议落到数据里（代码说了算：检查 id、类型）。返回 (条目, 说明)。"""
    kind = r.get("kind") if r.get("kind") in KINDS else "memo"
    repeat = r.get("repeat") if r.get("repeat") in REPEATS else None
    target = next((i for i in items if i["id"] == r.get("merge_into") and i["kind"] == kind), None)
    if target:                                            # 补充 / 改正已有的一条：保留改之前的版本
        target.setdefault("history", []).append(
            {k: target.get(k) for k in ("text", "when", "repeat") if target.get(k) is not None} | {"at": stamp()})
        when = r.get("when") or target.get("when")
        old_when = target.get("when")
        # 保护：合并时模型给的新日期比原来还早、又早于说话那天，多半是算错了（实测 8B 把「改到四点」改回了昨天）
        # → 保留原来的日期，只换时间
        if when and old_when and when[:10] < old_when[:10] and when[:10] < at[:10]:
            when = old_when[:10] + when[10:]
        target.update(text=r["text"], when=when, updated=stamp())
        if kind == "task":
            target["repeat"] = repeat or target.get("repeat")
        target.setdefault("said", []).append(said)
        print(f"[整理{'·自动' if source == 'passive' else ''}] {KINDS[kind]}（合并进 #{target['id']}）：{target['text']}")
        return target
    if kind == "log":
        if not r.get("completes"):
            try:
                r["completes"] = await match_task(r["text"], items, base_url, model)
            except Exception:
                pass
        task = next((i for i in items if i["id"] == r.get("completes") and i["kind"] == "task"), None)
        if task:
            item = complete(items, task, r["text"], said, at)
            note = f"（完成任务 #{task['id']} {task['text']}" + ("，周期任务继续保留）" if task.get("repeat") else "，已归档）")
        else:
            item = {"id": next_id(items), "kind": "log", "text": r["text"], "time": at,
                    "completes": None, "said": [said]}
            items.append(item)
            note = ""
    else:
        item = {"id": next_id(items), "kind": kind, "text": r["text"], "when": r.get("when"),
                "created": at, "said": [said]}
        if kind == "task":
            item.update(repeat=repeat, done=False, done_dates=[])
        items.append(item)
        note = f"（{REPEATS[repeat]}）" if repeat else ""
    item.setdefault("source", source)
    print(f"[整理{'·自动' if source == 'passive' else ''}] {KINDS[kind]}：{item['text']}{note}")
    return item


def queue_pending(items, text, at, passive=False):
    item = {"id": next_id(items), "kind": "pending", "text": text, "time": at, "said": [text], "passive": passive}
    items.append(item)
    save(items)
    return item


async def handle(said, base_url, model, at=None, context=""):
    """「欧米欧米」之后的话：一定记下来。LLM 不可用时存成「待整理」，之后由 process_pending() 补整理。"""
    items = load()
    at = at or stamp()
    try:
        r = await classify(said, items, base_url, model, at, context)
    except Exception as e:
        print(f"[整理] LLM 不可用（{e}），先存进待整理")
        return queue_pending(items, said, at)
    item = await apply(items, r, said, at, base_url, model)
    save(items)
    return item


PASSIVE_PROMPT = """你是一个随身语音助手的整理员，帮用户自动记日记。下面是用户最近自己说的话（语音转写，可能有错别字）。
这些话不是对你下的指令，是用户日常说话、聊天、自言自语。只挑出真正值得记下来的，大多数时候应该一条都不挑：
- task：用户明确说要去做的事（「我明天得去趟银行」「周五前要交报告」）
- log：值得写进日记的、用户已经做了或发生的事（「刚跑完五公里」「今天把外壳打印出来了」）
- memo：值得记住的具体信息（地址、密码、某人的生日、一个想法）
寒暄、闲聊、语气词、看视频时跟着念、和别人的普通对话、意思不完整或听不清的，一律不要。
字段规则和下面一样：text 简洁中文；when 为 ISO 时间或 null（现在是 {now}，{weekday}）；repeat 为 daily/weekdays/weekly/monthly 或 null；
completes 填完成的未完成任务 id 或 null；merge_into 填补充/修改的同类记录 id 或 null。

未完成的任务和备忘，以及最近 15 分钟刚记下的（标「刚记的」，可以被补充或改正）：
{existing}

最近的对话（只用来理解前后文，比如「刚才那个想法」「上面说的」指什么；不要从里面另外提取条目）：
{context}

用户说的话：
{said}
/no_think"""

PASSIVE_SCHEMA = {"type": "object", "properties": {"items": {"type": "array", "items": SCHEMA}}, "required": ["items"]}


async def handle_passive(text, base_url, model, at=None, context=""):
    """你日常说的话：交给 Qwen 判断值不值得记，可能一条都不记。返回记下的条目列表。"""
    items = load()
    at = at or stamp()
    now = dt.datetime.strptime(at, "%Y-%m-%d %H:%M")
    try:
        r = await ask(base_url, model, PASSIVE_PROMPT.format(
            now=at, weekday=date_table(now),
            existing=context_items(items, at), context=context or "（无）", said=text), PASSIVE_SCHEMA)
    except Exception as e:
        print(f"[整理·自动] LLM 不可用（{e}），先存进待整理")
        return [queue_pending(items, text, at, passive=True)]
    out = [await apply(items, x, text, at, base_url, model, "passive") for x in r.get("items", [])[:3]]
    if out:
        save(items)
    return out


# ---------------- 待整理队列 + LM Studio ----------------
async def llm_ready(base_url):
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=3)) as s:
            async with s.get(f"{base_url}/models") as r:
                return r.status == 200
    except Exception:
        return False


async def process_pending(base_url, model):
    """把待整理的条目按原来的时间逐条交给 LLM。返回整理好的条目列表。"""
    done = []
    for p in [i for i in load() if i["kind"] == "pending"]:
        if not await llm_ready(base_url):
            break
        save([i for i in load() if i["id"] != p["id"]])       # 先拿掉这条，再按原话重新整理
        if p.get("passive"):
            got = await handle_passive(p["text"], base_url, model, at=p["time"])
        else:
            got = [await handle(p["text"], base_url, model, at=p["time"])]
        done += got
        if any(i["kind"] == "pending" for i in got):           # 又失败了：停下，下次再试
            break
    return done


def start_lmstudio(model):
    """LM Studio 的服务没开时，用它自带的 lms 命令行在后台启动服务并加载模型。"""
    import os
    import subprocess
    lms = Path(os.environ.get("USERPROFILE", "")) / ".lmstudio" / "bin" / "lms.exe"
    if not lms.exists():
        print("[整理] 没找到 LM Studio 的 lms 命令，请手动打开 LM Studio 的服务")
        return False
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    subprocess.run([str(lms), "server", "start"], capture_output=True, creationflags=flags, timeout=60)
    subprocess.run([str(lms), "load", model, "-y"], capture_output=True, creationflags=flags, timeout=300)
    print(f"[整理] 已启动 LM Studio 服务并加载 {model}")
    return True
