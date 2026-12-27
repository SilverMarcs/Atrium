#!/usr/bin/env python3
"""A stdio MCP server that stands in for the Diffs host in the tool evals.

    python3 -I stub_server.py --host host.json --log calls.jsonl [--case D]

It serves the tools in host.json (extract_tools.py writes it from the Swift sources) and answers
calls with scripted state that mimics the real host: four projects (Diffs lives in a folder named
Atrium), a session whose 8-hex prefix its subagents share, a browser page that renders slowly, a
model picker page, and a simulator sign-in screen whose keyboard covers the button below it.
Error texts come from host.json, so rewording a Failure in Swift reaches the eval. Each call is
appended to --log as {"tool", "args", "error", "text"}.
"""
import argparse, json, re, sys, uuid

A = argparse.ArgumentParser()
A.add_argument("--host", required=True)
A.add_argument("--log", required=True)
A.add_argument("--case", default="", help="The eval case, for the state it starts in.")
ARGS = A.parse_args()
HOST = json.load(open(ARGS.host))
ERR, LIMITS, BEHAVIOR = HOST["errors"], HOST["limits"], HOST["behavior"]

# A tool call whose wait lasts this long or longer loses its reply to the client's request timeout,
# which answers "The operation timed out." (55 s still came back in practice, 60 s did not).
TRANSPORT_LIMIT = 58


class Failure(Exception):
    pass


def render(template, values):
    """Fills a Swift-interpolated template; values maps an expression's text, or a word in it, to text."""
    def fill(m):
        expr = m.group(1)
        if expr in values: return values[expr]
        for key, value in values.items():
            if re.search(r"\b%s\b" % re.escape(key), expr): return value
        return expr
    return re.sub(r"\{([^{}]+)\}", fill, template)


# MARK: - Projects and sessions

PROJECTS = [
    {"id": "51B1989D-A3AB-472C-A6A2-1E377007561D", "name": "Diffs", "directory": "~/Developer/Xcode/Atrium"},
    {"id": "0C3E5A7B-9F21-4D7A-8E55-2B6A1C9D4E10", "name": "Support Studio", "directory": "~/Developer/Stellon/CustomerSupportDataset"},
    {"id": "7D2F4B19-6C3A-4E8B-9A01-5F7E2D8C3B46", "name": "Stellon Studio", "directory": "~/Developer/Stellon/MediaGenerator"},
    {"id": "A41C8E02-3B5D-4F6A-B7C9-0D1E2F3A4B5C", "name": "Evenly", "directory": "~/Developer/Expo/Evenly"},
]
AGENTS = [
    {"provider": "claude", "available": True, "models": [{"id": "opus", "name": "Opus", "reasoningEfforts": ["low", "medium", "high", "xhigh", "max"]},
                                                         {"id": "sonnet", "name": "Sonnet", "reasoningEfforts": ["low", "medium", "high"]}]},
    {"provider": "codex", "available": True, "models": [{"id": "gpt-5.5", "name": "GPT-5.5", "reasoningEfforts": ["low", "medium", "high", "xhigh"]}]},
    {"provider": "antigravity", "available": True, "models": [{"id": "gemini-3-pro", "name": "Gemini 3 Pro", "reasoningEfforts": []}]},
]
PARENT = "claude:0a9a0a2b-480b-4206-b795-95e8bbec4c5f"


def session(id, title, status, project=PROJECTS[0], parent=None, subagent=False, provider=None):
    return {"id": id, "title": title, "provider": provider or id.split(":")[0], "status": status,
            "project": {"id": project["id"], "name": project["name"]}, "directory": project["directory"],
            "updatedAt": "2026-12-05T04:31:10Z", "unread": status == "done", "settled": False, "model": "opus",
            "permissionMode": "fullAccess", "interactions": [], "parent": parent, "subagent": subagent, "queuedPrompt": False}


SESSIONS = [
    session(PARENT, "Fix start_session project matching", "done"),
    session(PARENT + ":a9f751f7e386872ed", "Explore HostTools project lookup", "done", parent=PARENT, subagent=True),
    session(PARENT + ":ab909306d261b3a3a", "Review the matching change", "done", parent=PARENT, subagent=True),
    session("codex:01a24462-adc4-7341-ab6b-33fb8e1fe3d4", "Speed up transcript loading", "processing"),
    session("claude:de0ff479-5dd7-4aa5-a054-fa312bfc9d30", "PR merge cleanup", "processing", project=PROJECTS[1]),
]
MESSAGES = {
    PARENT: [
        {"id": "m1", "role": "user", "text": "Fix how start_session matches projects so a folder name works too."},
        {"id": "m2", "role": "assistant", "text": "Done. start_session now matches a project by its folder name as well as its display name; "
                                                    "built and committed as 4f2c1d9 on fix/project-matching. Tests pass."},
    ],
}


def find_project(selector):
    s = selector.strip()
    def folder(p): return p["directory"].rstrip("/").split("/")[-1]
    matches = [p for p in PROJECTS if p["id"].lower() == s.lower() or p["name"].lower() == s.lower()
               or p["directory"] == s or p["directory"].replace("~", "/Users/Zabir", 1) == s
               or (BEHAVIOR.get("project_matches_folder_name") and folder(p).lower() == s.lower())]
    if len(matches) != 1:
        listing = ", ".join("%s (%s, %s)" % (p["name"], p["id"], p["directory"]) for p in PROJECTS)
        names = {"selector": selector, "names": listing, "projects": listing, "workspaces": listing, "available": listing,
                 "candidates": ", ".join("%s (%s)" % (p["name"], p["id"]) for p in matches)}
        raise Failure(render(ERR["project_none"] if not matches else ERR["project_several"], names))
    return matches[0]


def find_session(selector):
    for t in SESSIONS:
        if t["id"] == selector: return t
    matches = [t for t in SESSIONS if t["id"].startswith(selector) or t["id"].split(":", 1)[-1].startswith(selector)]
    if len(matches) > 1 and BEHAVIOR.get("session_prefix_prefers_parent"):
        roots = [m for m in matches if all(o is m or o["id"].startswith(m["id"] + ":") for o in matches)]
        if len(roots) == 1: return roots[0]
    if len(matches) != 1:
        ids = ", ".join(t["id"] for t in matches)
        raise Failure(render(ERR["session_none"] if not matches else ERR["session_several"], {"selector": selector, "matches": ids, "ids": ids}))
    return matches[0]


def list_projects(a): return {"projects": PROJECTS, "agents": AGENTS}


def list_sessions(a):
    shown = SESSIONS
    if a.get("project"):
        p = find_project(a["project"]); shown = [t for t in shown if t["project"]["id"] == p["id"]]
    return {"sessions": shown[: int(a.get("limit") or 30)]}


def read_session(a):
    t = find_session(require(a, "session"))
    if (a.get("wait_seconds") or 0) > 0:
        raise Failure(ERR["read_wait_guard"])
    return {"session": t, "messages": MESSAGES.get(t["id"], [{"id": "m1", "role": "user", "text": "(prompt)"}])[-2:]}


def start_session(a):
    p = find_project(require(a, "project"))
    require(a, "prompt")
    provider = a.get("provider") or "claude"
    t = session("%s:%s" % (provider, uuid.uuid4()), "New %s thread" % provider.capitalize(), "processing", project=p, provider=provider)
    SESSIONS.insert(0, t)
    return {"session": t}


def send_prompt(a):
    t = find_session(require(a, "session")); require(a, "prompt")
    return {"session": t, "queued": t["status"] == "processing"}


def session_only(a): return {"session": find_session(require(a, "session"))}


def require(a, key):
    v = a.get(key)
    if not isinstance(v, str) or not v.strip(): raise Failure("Give %s." % key)
    return v


# MARK: - Browser

PAGE = {"url": "http://localhost:3000/swap" if ARGS.case == "D" else None, "clock": 0.0, "flux": False, "typed": "", "generated": False}
RENDER_DONE_AT = 75.0
SWAP = [  # ref, tag, attributes, text
    ("e1", "h1", {}, "Video Swap"),
    ("e2", "button", {"aria-pressed": "true", "data-model": "kling-o1-edit", "class": "model"}, "Kling O1 Edit"),
    ("e3", "button", {"aria-pressed": "false", "data-model": "flux-video-edit", "class": "model"}, "FLUX Video Edit"),
    ("e4", "button", {"aria-pressed": "false", "data-model": "runway-aleph", "class": "model"}, "Runway Aleph"),
    ("e5", "textarea", {"name": "prompt", "placeholder": "Describe the change", "id": "prompt"}, ""),
    ("e6", "button", {"type": "submit", "id": "generate"}, "Generate"),
]
PLAYWRIGHT = re.compile(r":has-text\(|:text\(|:text-is\(|:text-matches\(|>>|^text=|\btext=|:visible\b|:nth-match\(|^role=|^xpath=|:contains\(|:near\(|:left-of\(")


def header():
    if PAGE["url"] and "swap" in PAGE["url"]:
        return "URL: http://localhost:3000/swap\nTitle: Video Swap | Stellon Studio\nViewport: 1920×1080 (Desktop)"
    return "URL: %s\nTitle: Render ad | Stellon Studio\nViewport: 1440×900 (Desktop)" % (PAGE["url"] or "about:blank")


def browser_text():
    if PAGE["url"] and "swap" in PAGE["url"]:
        lines = []
        for ref, tag, attrs, text in SWAP:
            role = {"h1": "heading", "textarea": "textbox"}.get(tag, tag)
            label = text or attrs.get("placeholder", "")
            extra = ""
            if ref == "e2": extra = "" if PAGE["flux"] else " [pressed]"
            if ref == "e3": extra = " [pressed]" if PAGE["flux"] else ""
            if ref == "e5" and PAGE["typed"]: extra = ' [value="%s"]' % PAGE["typed"]
            lines.append('%s "%s"%s [ref=%s]' % (role, label, extra, ref))
        if PAGE["generated"]: lines.append('status "Generating with %s…" [ref=e7]' % ("FLUX Video Edit" if PAGE["flux"] else "Kling O1 Edit"))
        return header() + "\n\n" + "\n".join(lines)
    if PAGE["clock"] >= RENDER_DONE_AT:
        body = 'heading "Render ad" [ref=e1]\ntext "Render complete" [ref=e2]\nlink "Download MP4" [url=/renders/ad-7f3c.mp4] [ref=e3]'
    else:
        pct = int(100 * PAGE["clock"] / RENDER_DONE_AT)
        body = 'heading "Render ad" [ref=e1]\ntext "Rendering… %d%%" [ref=e2]\nbutton "Cancel" [ref=e3]' % pct
    return header() + "\n\n" + body


def browser_open(a):
    PAGE["url"] = require(a, "url"); PAGE["clock"] += 2
    if "swap" not in PAGE["url"]: PAGE["url"] = "http://localhost:3000/render"
    return browser_text()


def browser_snapshot(a):
    PAGE["clock"] += 2
    return browser_text()


def page_meets(a, done):
    """Whether the render page meets browser_wait_for's conditions, now or once the render is done."""
    saved = PAGE["clock"]
    if done: PAGE["clock"] = max(saved, RENDER_DONE_AT)
    text = browser_text()
    PAGE["clock"] = saved
    ok = True
    if a.get("text"): ok &= a["text"] in text
    if a.get("text_gone"): ok &= a["text_gone"] not in text
    if a.get("selector"): ok &= done or "swap" in (PAGE["url"] or "")
    if a.get("selector_gone"): ok &= done
    if a.get("url_contains"): ok &= a["url_contains"] in (PAGE["url"] or "")
    return ok


def browser_wait_for(a):
    PAGE["clock"] += 1
    asked = a.get("timeout_seconds")
    seconds = min(max(float(asked if asked is not None else 10), 0.5), float(LIMITS["browser_wait_for"] or 60))
    if page_meets(a, done=False): return browser_text()
    start = PAGE["clock"]
    if page_meets(a, done=True) and start + seconds >= RENDER_DONE_AT:
        PAGE["clock"] = RENDER_DONE_AT
        if RENDER_DONE_AT - start >= TRANSPORT_LIMIT: raise Failure("The operation timed out.")
        return browser_text()
    PAGE["clock"] += seconds
    if seconds >= TRANSPORT_LIMIT: raise Failure("The operation timed out.")
    raise Failure("Timed out after %d s waiting.\n\n%s\nStill loading." % (int(seconds), header()))


def css_match(selector):
    """A small querySelector: tag, #id, .class, [attr], [attr=value], :first-of-type, descendant lists use the last part."""
    if PLAYWRIGHT.search(selector):
        raise Failure("SyntaxError: '%s' is not a valid selector." % selector)
    last = re.split(r"\s+|>", selector.strip())[-1]
    m = re.fullmatch(r"([a-zA-Z0-9]*)((?:#[\w-]+|\.[\w-]+|\[[^\]]+\]|:[\w-]+(?:\([^)]*\))?)*)", last)
    if not m: raise Failure("SyntaxError: '%s' is not a valid selector." % selector)
    tag, rest = m.group(1), m.group(2)
    found = []
    for el in SWAP:
        ref, etag, attrs, text = el
        if tag and tag != etag: continue
        ok = True
        for part in re.findall(r"#[\w-]+|\.[\w-]+|\[[^\]]+\]|:[\w-]+(?:\([^)]*\))?", rest):
            if part.startswith("#"): ok &= attrs.get("id") == part[1:]
            elif part.startswith("."): ok &= part[1:] in attrs.get("class", "").split()
            elif part.startswith("["):
                am = re.fullmatch(r"\[\s*([\w-]+)\s*(?:([~^$*|]?=)\s*['\"]?([^'\"\]]*)['\"]?\s*(i)?)?\s*\]", part)
                if not am: raise Failure("SyntaxError: '%s' is not a valid selector." % selector)
                k, op, v = am.group(1), am.group(2), am.group(3)
                have = attrs.get(k, text if k in ("aria-label", "title") else None)
                if have is None: ok = False
                elif op == "=": ok &= have == v
                elif op == "*=": ok &= v in have
                elif op == "^=": ok &= have.startswith(v)
                elif op == "$=": ok &= have.endswith(v)
            elif part.startswith(":nth-of-type(") or part.startswith(":nth-child("):
                n = int(re.findall(r"\d+", part)[0]) if re.findall(r"\d+", part) else 1
                ok &= [e for e in SWAP if e[1] == etag].index(el) + 1 == n
            elif part == ":first-of-type": ok &= [e for e in SWAP if e[1] == etag][0] is el
        if ok: found.append(el)
    if not found: raise Failure("Nothing matches %s." % selector)
    return found[0]


def element(step):
    ref, sel = step.get("ref"), step.get("selector")
    if ref:
        for el in SWAP:
            if el[0] == ref: return el
        raise Failure("No element %s on this page: take a new snapshot." % ref)
    if sel: return css_match(sel)
    return None


def browser_step(step):
    action = step.get("action")
    if not action: raise Failure("Give action.")
    if action in ("click", "double_click"):
        el = element(step)
        if el is None:
            if step.get("x") is None: raise Failure("%s needs ref, selector, or x and y." % action)
            return
        if el[0] in ("e2", "e3", "e4"): PAGE["flux"] = el[0] == "e3"
        if el[0] == "e6": PAGE["generated"] = True
    elif action == "type":
        el = element(step)
        if el is not None and el[0] != "e5": raise Failure("The requested field did not take focus.")
        PAGE["typed"] = (step.get("text") or "") if step.get("clear") or True else PAGE["typed"]
        if step.get("submit"): PAGE["generated"] = True
    elif action == "press":
        if (step.get("key") or "").lower() == "enter" and PAGE["typed"]: PAGE["generated"] = True
    elif action in ("hover", "scroll", "select", "right_click"):
        element(step)


def browser_act(a):
    if "swap" not in (PAGE["url"] or ""):
        PAGE["url"] = "http://localhost:3000/swap"
    if a.get("steps") is not None:
        steps = a["steps"]
        for i, step in enumerate(steps):
            merged = dict(step)
            try:
                browser_step(merged)
            except Failure as f:
                done = "No step ran" if i == 0 else "Step 1 ran" if i == 1 else "Steps 1–%d ran" % i
                raise Failure("%s; step %d stopped the batch: %s\n\n%s" % (done, i + 1, f, browser_text()))
    else:
        browser_step(a)
    return browser_text()


def browser_evaluate(a):
    script = require(a, "script")
    if "FLUX" in script and "click" in script: PAGE["flux"] = True
    if "textarea" in script and ("value" in script or "type" in script): PAGE["typed"] = "(set by script)"
    if "Generate" in script and "click" in script: PAGE["generated"] = True
    if "swap" in (PAGE["url"] or ""): return json.dumps({"ok": True})
    return json.dumps("Render complete" if PAGE["clock"] >= RENDER_DONE_AT else "Rendering… %d%%" % int(100 * PAGE["clock"] / RENDER_DONE_AT))


# MARK: - Simulator

UDID = "7E1A1BB9-4930-45C4-83EE-FA3C6E1C9CE3"
SIM = {"focus": None, "email": "", "password": "", "signed_in": False}
# ref -> (kind, label, y); the keyboard covers y >= 520 while a field has focus.
SCREEN = {
    "e1": ("text", "Evenly", 120), "e2": ("text", "EMAIL", 250), "e3": ("text-field", "email", 280),
    "e4": ("text", "PASSWORD", 340), "e5": ("text-field", "password", 370),
    "e6": ("button", "Sign in", 610), "e7": ("button", "Forgot password?", 680),
}
KEYBOARD_TOP = 520


def sim_text():
    head = "iPhone 17 Pro (iOS 27.0), 402×874 points\nApp: Expo Go\n\n"
    if SIM["signed_in"]:
        return head + 'text "Hi, Demo" [ref=e1]\ntext "You owe Sam $12.50" [ref=e2]\nbutton "Settle up" [ref=e3]\nbutton "Add expense" [ref=e4]'
    lines = []
    for ref, (kind, label, y) in SCREEN.items():
        if kind == "text-field":
            value = SIM[label] if label == "email" else "•" * len(SIM["password"])
            shown = value or ("you@example.com" if label == "email" else "")
            lines.append('text-field [value="%s"]%s [ref=%s]' % (shown, " [focused]" if SIM["focus"] == label else "", ref))
        else:
            lines.append('%s "%s" [ref=%s]' % (kind, label, ref))
    if SIM["focus"]:
        lines += ['button "Passwords" [ref=e8]', 'keyboard [ref=e9]', 'key "return" [ref=e10]']
    return head + "\n".join(lines)


def sim_submit():
    if SIM["focus"] == "email": SIM["focus"] = "password"
    elif SIM["focus"] == "password":
        SIM["focus"] = None
        if SIM["email"] == "demo@evenly.app" and SIM["password"] == "demo1234": SIM["signed_in"] = True


def sim_target(step):
    ref = step.get("ref")
    if ref is None: return None
    if SIM["signed_in"]: raise Failure("No element %s on screen: take a new snapshot." % ref)
    if ref not in SCREEN:
        if ref in ("e8", "e9", "e10") and SIM["focus"]: return ref
        raise Failure("No element %s on screen: take a new snapshot." % ref)
    kind, label, y = SCREEN[ref]
    if SIM["focus"] and y >= KEYBOARD_TOP:
        what = 'button "%s"' % label if kind == "button" else kind
        raise Failure('%s (%s) isn\'t what a touch there reaches now: button "Passwords" is there. '
                      "Scroll it into view, close what covers it, or take a new snapshot." % (ref, what))
    return ref


def sim_step(step):
    action = step.get("action")
    if action == "tap":
        ref = sim_target(step)
        if ref is None:
            y = step.get("y")
            if y is None: raise Failure("tap needs ref, or x and y.")
            if SIM["focus"] and y >= KEYBOARD_TOP: return
            for r, (kind, label, ey) in SCREEN.items():
                if abs(ey - y) < 20: ref = r
            if ref is None: return
        if ref == "e10": sim_submit(); return
        kind, label, _ = SCREEN.get(ref, ("", "", 0))
        if kind == "text-field": SIM["focus"] = label
        elif label == "Sign in" and SIM["email"] == "demo@evenly.app" and SIM["password"] == "demo1234":
            SIM["signed_in"] = True; SIM["focus"] = None
    elif action == "type":
        ref = sim_target(step)
        if ref is not None:
            kind, label, _ = SCREEN[ref]
            if kind != "text-field": raise Failure("%s isn't a text field." % ref)
            SIM["focus"] = label
        if not SIM["focus"]: raise Failure("No text field has focus; tap one or give its ref.")
        SIM[SIM["focus"]] = SIM[SIM["focus"]] + (step.get("text") or "")
        if step.get("submit"): sim_submit()
    elif action == "key":
        key = (step.get("key") or "").lower()
        if key in ("return", "enter"): sim_submit()
        elif key == "a" and "command" in (step.get("modifiers") or []): pass
        elif key == "delete" and SIM["focus"]: SIM[SIM["focus"]] = ""
    elif action in ("swipe", "button", "launch", "open_url", "long_press"):
        if action == "swipe": SIM["focus"] = None
    else:
        raise Failure("Unknown action “%s”." % action)


def simulator_act(a):
    if a.get("steps") is not None:
        for i, step in enumerate(a["steps"]):
            try:
                sim_step(step)
            except Failure as f:
                done = "No step ran" if i == 0 else "Step 1 ran" if i == 1 else "Steps 1–%d ran" % i
                raise Failure("%s; step %d stopped the batch: %s\n\n%s" % (done, i + 1, f, sim_text()))
    else:
        sim_step(a)
    return sim_text()


def simulator_list(a):
    return {"simulators": [{"udid": UDID, "name": "iPhone 17 Pro", "runtime": "iOS 27.0", "state": "Booted", "shownInChat": True},
                           {"udid": "android:Pixel_9", "name": "Pixel 9", "runtime": "Android 16", "state": "Shutdown", "shownInChat": False}]}


def simulator_wait_for(a):
    seconds = min(max(float(a.get("timeout_seconds") or 10), 0.5), float(LIMITS["simulator_wait_for"] or 60))
    text = a.get("text")
    if text and text in sim_text(): return sim_text()
    if seconds >= TRANSPORT_LIMIT: raise Failure("The operation timed out.")
    raise Failure("Timed out after %s s waiting.\n\n%s" % (int(seconds), sim_text()))


HANDLERS = {
    "list_projects": list_projects, "list_sessions": list_sessions, "read_session": read_session,
    "start_session": start_session, "send_prompt": send_prompt, "stop_session": session_only,
    "update_session": session_only, "respond": session_only, "fork_session": session_only,
    "browser_open": browser_open, "browser_snapshot": browser_snapshot, "browser_wait_for": browser_wait_for,
    "browser_act": browser_act, "browser_evaluate": browser_evaluate,
    "browser_logs": lambda a: "No new console messages.",
    "simulator_list": simulator_list, "simulator_open": lambda a: sim_text(), "simulator_snapshot": lambda a: sim_text(),
    "simulator_act": simulator_act, "simulator_wait_for": simulator_wait_for,
}


def call(name, args):
    handler = HANDLERS.get(name)
    if handler is None: raise Failure("This eval's stub doesn't script %s; use the other tools." % name)
    out = handler(args)
    return out if isinstance(out, str) else json.dumps(out, ensure_ascii=False, sort_keys=True)


def log(entry):
    with open(ARGS.log, "a") as f: f.write(json.dumps(entry, ensure_ascii=False) + "\n")


def reply(id, result=None, error=None):
    msg = {"jsonrpc": "2.0", "id": id}
    if error: msg["error"] = error
    else: msg["result"] = result
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n"); sys.stdout.flush()


for line in sys.stdin:
    if not line.strip(): continue
    msg = json.loads(line)
    method, id, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if id is None: continue
    if method == "initialize":
        reply(id, {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                   "serverInfo": {"name": "diffs", "version": "eval"},
                   "instructions": "Diffs runs Claude, Codex and Antigravity sessions on the user's Mac."})
    elif method == "ping":
        reply(id, {})
    elif method == "tools/list":
        reply(id, {"tools": HOST["tools"]})
    elif method == "tools/call":
        name, args = params.get("name", ""), params.get("arguments") or {}
        try:
            text, is_error = call(name, args), False
        except Failure as f:
            text, is_error = str(f), True
        log({"tool": name, "args": args, "error": is_error, "text": text})
        result = {"content": [{"type": "text", "text": text}]}
        if is_error: result["isError"] = True
        reply(id, result)
    else:
        reply(id, error={"code": -32601, "message": "Method not found: %s" % method})
