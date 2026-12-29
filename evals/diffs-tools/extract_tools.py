#!/usr/bin/env python3
"""Extracts the Diffs MCP tools, and the host behavior the eval stub mimics, from the Swift sources.

    python3 evals/diffs-tools/extract_tools.py [--src <repo root>] [--out evals/diffs-tools/host.json]

Writes:
  tools   -- name, description, inputSchema and alwaysLoad for every Tool(...) in HostTools,
             BrowserTools and SimulatorTools, as tools/list serves them.
  errors  -- Failure message templates the stub returns, with Swift `\\(expr)` turned into `{expr}`.
  limits  -- the timeout_seconds clamps of the wait tools.
  behavior -- flags for host behavior that changed on purpose (see BEHAVIOR_MARKERS).

It parses a small subset of Swift (string literals, array/dict literals, ToolSchema calls) and
resolves the few other expressions through KNOWN. Run it again after editing the Swift.
"""
import argparse, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS_DIR = None  # set from --src
TOOL_FILES = ["HostTools.swift", "BrowserTools.swift", "SimulatorTools.swift"]

# Expressions the tool definitions use that aren't literals.
KNOWN = {
    "AgentThreadStatus.allCases.map(\\.toolName)": ["processing", "waiting", "done", "idle", "failed", "stopped", "offline"],
    "AgentProvider.allCases.map(\\.rawValue)": ["codex", "claude", "antigravity"],
    "PermissionMode.allCases.map(\\.rawValue)": ["supervised", "acceptEdits", "auto", "fullAccess"],
    "ChatPages.toolName": "show_page",
    "Self.devices": ["iPhoneSE", "iPhone", "iPhoneProMax", "iPadMini", "iPad", "laptop", "desktop"],
    "SimulatorInput.Button.named.keys.sorted() + [\"back\", \"recents\"]": ["home", "lock", "siri", "volume_down", "volume_up", "back", "recents"],
    "SecretRequests.longestWait.components.seconds": 3600,
    "SecretRequests.defaultWait.components.seconds": 600,
    "AgentRecordings.limitMinutes": 2,
}

# Markers in the source for host behavior the fix may change; the stub reads these flags.
BEHAVIOR_MARKERS = {
    # start_session/list_sessions match a project by its folder's name too.
    "project_matches_folder_name": ("HostTools.swift", r"lastPathComponent"),
    # A session ID prefix shared only by a session and its subagents picks the session.
    "session_prefix_prefers_parent": ("HostTools.swift", r'hasPrefix\(\w+\.id \+ ":"\)'),
}


def strip_comments(src):
    out, i, n = [], 0, len(src)
    while i < n:
        if src.startswith('"""', i):
            j = src.index('"""', i + 3)
            out.append(src[i:j + 3]); i = j + 3
        elif src[i] == '"':
            j = i + 1
            while src[j] != '"':
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1]); i = j + 1
        elif src.startswith("//", i):
            j = src.find("\n", i); i = n if j < 0 else j
        else:
            out.append(src[i]); i += 1
    return "".join(out)


def balanced_end(s, i):
    """Index just past the bracketed group that opens at s[i]."""
    pairs = {"(": ")", "[": "]", "{": "}"}
    stack, j = [pairs[s[i]]], i + 1
    while stack:
        c = s[j]
        if s.startswith('"""', j):
            j = s.index('"""', j + 3) + 3; continue
        if c == '"':
            j = string_end(s, j); continue
        if c in pairs: stack.append(pairs[c])
        elif c == stack[-1]: stack.pop()
        j += 1
    return j


def string_end(s, i):
    j = i + 1
    while s[j] != '"':
        if s[j] == "\\":
            j = balanced_end(s, j + 1) if s[j + 1] == "(" else j + 2
        else:
            j += 1
    return j + 1


def split_top(s, sep=","):
    parts, depth, cur, i = [], 0, [], 0
    while i < len(s):
        if s.startswith('"""', i):
            j = s.index('"""', i + 3) + 3; cur.append(s[i:j]); i = j; continue
        c = s[i]
        if c == '"':
            j = string_end(s, i); cur.append(s[i:j]); i = j; continue
        if c in "([{": depth += 1
        elif c in ")]}": depth -= 1
        if c == sep and depth == 0:
            parts.append("".join(cur)); cur = []
        else:
            cur.append(c)
        i += 1
    if "".join(cur).strip(): parts.append("".join(cur))
    return [p.strip() for p in parts]


class Ctx:
    def __init__(self, src, locals_):
        self.src, self.locals = src, locals_

    def static(self, name):
        m = re.search(r"static let %s(?:\s*:\s*\w+)?\s*=\s*" % re.escape(name), self.src)
        if not m: return None
        start = m.end()
        if self.src[start] in "[(":
            return self.eval(self.src[start:balanced_end(self.src, start)])
        return self.eval(self.src[start:self.src.index("\n", start)].strip())

    def interp(self, expr, template):
        if template: return "{" + expr + "}"
        v = self.eval(expr)
        return str(v)

    def string(self, lit, template=False):
        if lit.startswith('"""'):
            body = lit[3:-3]
            lines = body.split("\n")[1:]
            indent = len(lines[-1]) - len(lines[-1].lstrip(" "))
            lines = [l[indent:] for l in lines[:-1]]
            raw = ""
            for l in lines:
                raw += l[:-1] if l.endswith("\\") and not l.endswith("\\\\") else l + "\n"
            raw = raw[:-1] if raw.endswith("\n") else raw
        else:
            raw = lit[1:-1]
        out, i = [], 0
        while i < len(raw):
            c = raw[i]
            if c == "\\" and i + 1 < len(raw):
                nxt = raw[i + 1]
                if nxt == "(":
                    j = balanced_end(raw, i + 1)
                    out.append(self.interp(raw[i + 2:j - 1], template)); i = j; continue
                out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}.get(nxt, nxt)); i += 2; continue
            out.append(c); i += 1
        return "".join(out)

    def eval(self, e):
        e = e.strip()
        parts = split_top(e, "+")
        if len(parts) > 1 and all(p.startswith('"') for p in parts):
            return "".join(self.string(p) for p in parts)
        if e.startswith('"'): return self.string(e)
        if re.fullmatch(r"-?\d+", e): return int(e)
        if re.fullmatch(r"-?\d+\.\d+", e): return float(e)
        if e in ("true", "false"): return e == "true"
        if e in KNOWN: return KNOWN[e]
        if e in self.locals: return self.locals[e]
        m = re.fullmatch(r"Double\((.+)\)", e)
        if m: return self.eval(m.group(1))
        if e.startswith(".seconds(") and e.endswith(")"): return self.eval(e[9:-1])
        m = re.fullmatch(r"Self\.(\w+)", e)
        if m:
            v = self.static(m.group(1))
            if v is not None: return v
        m = re.fullmatch(r"(\w+)\.(\w+)", e)
        if m and os.path.exists(os.path.join(TOOLS_DIR, m.group(1) + ".swift")):
            v = Ctx(strip_comments(open(os.path.join(TOOLS_DIR, m.group(1) + ".swift")).read()), {}).static(m.group(2))
            if v is not None: return v
        if e.startswith("[") and balanced_end(e, 0) == len(e):
            inner = e[1:-1].strip()
            if inner == ":": return {}
            items = split_top(inner)
            if items and all(len(split_top(it, ":")) == 2 and not it.startswith('"""') for it in items) and ":" in items[0] \
                    and split_top(items[0], ":")[0].startswith('"'):
                d = {}
                for it in items:
                    k, v = split_top(it, ":")
                    d[self.eval(k)] = self.eval(v)
                return d
            return [self.eval(it) for it in items]
        m = re.fullmatch(r"ToolSchema\.(\w+)\((.*)\)", e, re.S)
        if m:
            fn, args = m.group(1), split_top(m.group(2))
            vals = [self.eval(a) for a in args]
            desc = None
            if fn == "choice":
                prop = {"type": "string", "enum": vals[0]}; desc = vals[1] if len(vals) > 1 else None
            elif fn == "strings":
                prop = {"type": "array", "items": {"type": "string"}}; desc = vals[0] if vals else None
            else:
                prop = {"type": fn}; desc = vals[0] if vals else None
            if desc is not None: prop["description"] = desc
            return prop
        sys.stderr.write("extract_tools: unknown expression, left as text: %s\n" % e[:120])
        return "<%s>" % e


def tools_in(path):
    src = strip_comments(open(path).read())
    body_start = src.index("var tools: [Tool]")
    head = src[body_start:balanced_end(src, src.index("{", body_start))]
    locals_ = {}
    ctx = Ctx(src, locals_)
    for m in re.finditer(r"let (\w+) = (ToolSchema\.\w+\((?:[^()]|\([^()]*\))*\))", head):
        locals_[m.group(1)] = ctx.eval(m.group(2))
    m = re.search(r"static let udidProperty = (ToolSchema\.string\(\s*(\"[^\n]*\")\))", src)
    if m: KNOWN["Self.udidProperty"] = ctx.eval(m.group(1))
    out = []
    for m in re.finditer(r"\bTool\(", head):
        call = head[m.end() - 1:balanced_end(head, m.end() - 1)]
        args = {}
        for part in split_top(call[1:-1]):
            k, _, v = part.partition(":")
            args[k.strip()] = v.strip()
        props = ctx.eval(args["properties"])
        tool = {
            "name": ctx.eval(args["name"]),
            "description": ctx.eval(args["description"]),
            "inputSchema": {"type": "object", "properties": props,
                            "required": ctx.eval(args["required"]) if "required" in args else [],
                            "additionalProperties": False},
        }
        if args.get("alwaysLoads") == "true": tool["_meta"] = {"anthropic/alwaysLoad": True}
        out.append(tool)
    return out, src


def func_body(src, signature):
    i = src.index(signature)
    return src[i:balanced_end(src, src.index("{", i))]


def literals(body, template=True):
    ctx = Ctx("", {})
    out, i = [], 0
    while i < len(body):
        if body.startswith('"""', i):
            j = body.index('"""', i + 3) + 3; out.append(ctx.string(body[i:j], template)); i = j
        elif body[i] == '"':
            j = string_end(body, i); out.append(ctx.string(body[i:j], template)); i = j
        else:
            i += 1
    return out


def failures(body):
    """Message templates of the Failure(...) throws in a function body, in order."""
    out = []
    for m in re.finditer(r"Failure\(", body):
        arg = body[m.end() - 1:balanced_end(body, m.end() - 1)]
        out += [l for l in literals(arg) if len(l) > 12]
    return out


def clamp(body):
    m = re.search(r'timeout_seconds"\)\s*\?\?\s*[\d.]+\s*,\s*[\d.]+\s*\)\s*,\s*((?:Double\()?[\w.]+\)?)\s*\)', body)
    return m


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.abspath(os.path.join(HERE, "..", "..")))
    ap.add_argument("--out", default=os.path.join(HERE, "host.json"))
    a = ap.parse_args()
    global TOOLS_DIR
    tools_dir = TOOLS_DIR = os.path.join(a.src, "App/Host/Tools")
    if not os.path.isdir(tools_dir):  # Before the background host.
        tools_dir = TOOLS_DIR = os.path.join(a.src, "App/macOS/Host/Tools")
    tools, sources = [], {}
    for f in TOOL_FILES:
        t, src = tools_in(os.path.join(tools_dir, f))
        tools += t; sources[f] = src
    host = sources["HostTools.swift"]
    project_errors = failures(func_body(host, "private func project(_ selector: String"))
    session_errors = failures(func_body(host, "private func session(_ selector: String)"))
    errors = {
        "project_none": project_errors[0], "project_several": project_errors[1],
        "session_none": session_errors[0], "session_several": session_errors[1],
        "read_wait_guard": failures(func_body(host, "private func readSession("))[0],
    }
    limits = {}
    for f, key in (("BrowserTools.swift", "browser_wait_for"), ("SimulatorTools.swift", "simulator_wait_for")):
        body = func_body(sources[f], "private func waitFor(")
        m = clamp(body)
        expr = m.group(1) if m else None
        ctx = Ctx(sources[f], {})
        if expr and expr.startswith("Double(") and not expr.endswith(")"): expr += ")"
        limits[key] = ctx.eval(expr) if expr else None
    behavior = {}
    for flag, (f, pattern) in BEHAVIOR_MARKERS.items():
        behavior[flag] = bool(re.search(pattern, sources[f]))
    json.dump({"tools": tools, "errors": errors, "limits": limits, "behavior": behavior}, open(a.out, "w"), indent=1, ensure_ascii=False)
    print("wrote %s: %d tools, limits %s, behavior %s" % (a.out, len(tools), limits, behavior))


if __name__ == "__main__":
    main()
