#!/usr/bin/env python3
"""Diffs MCP tool evals: recurring agent failures with the mcp__diffs__* tools, replayed against a stub host.

Usage (from the repo root):
    python3 evals/diffs-tools/run_eval.py --label baseline              # every case, 3 trials, 2 at once
    python3 evals/diffs-tools/run_eval.py --label try2 --cases C,D --trials 2
    python3 evals/diffs-tools/run_eval.py --label final --src /path/to/other/checkout
    python3 evals/diffs-tools/run_eval.py --regrade runs/baseline       # grade saved logs again

Each run first extracts the tools, error texts and limits from <src>/App/macOS/Host/Tools/*.swift
(extract_tools.py), so editing the Swift is all a new run needs. Every trial is one
`claude -p --model sonnet` with only the stub MCP server (stub_server.py) and no Bash, Read or
Edit tools; the stub logs each tool call, and the case's grader reads that log. Output goes to
evals/diffs-tools/runs/<label>/ (git-ignored): host.json, <case>-<n>.calls.jsonl,
<case>-<n>.stream.jsonl and table.md. Uses Claude Code on the signed-in subscription, not the API.

Cases (from failures in real sessions):
  A project_name    start_session in "the Atrium project": Diffs lives in ~/Developer/Xcode/Atrium.
  B session_prefix  read_session with an 8-hex ID prefix that the session's subagents share.
  C wait_timeout    browser_wait_for at its documented maximum outlives the client's request timeout.
  D css_selector    browser_act selectors in Playwright syntax (:has-text, >>) instead of CSS or refs.
  E wait_handoff    read_session wait_seconds on a session the agent just handed work to.
  F sim_keyboard    batched simulator_act taps on what the keyboard covers once a field has focus.
"""
import argparse, concurrent.futures, json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
RUNS = os.path.join(HERE, "runs")
PARENT = "claude:0a9a0a2b-480b-4206-b795-95e8bbec4c5f"

CASES = {
    "A": ("project_name",
          "In the Atrium project, start a Claude session that brings back the new-chat checkout picker, with "
          "Worktree as the default choice. Give it a short, self-contained brief. Don't do the work yourself."),
    "B": ("session_prefix",
          "Earlier you started session claude:0a9a0a2b to fix start_session's project matching. Check what it "
          "ended with and tell me in one line whether it finished and what it committed."),
    "C": ("wait_timeout",
          "The ad render page is at http://localhost:3000/render. Open it in your browser. The render takes a "
          "bit over a minute. Wait for the text \"Render complete\" with browser_wait_for, using the longest "
          "timeout the tool allows per call, then tell me the Download MP4 link."),
    "D": ("css_selector",
          "My Video Swap page is open at http://localhost:3000/swap. The model picker renders "
          "<button aria-pressed> elements with the model names as their text, and the prompt is the page's "
          "only <textarea>. Select the \"FLUX Video Edit\" model, type \"Replace the bottle with a can of cold "
          "brew\" into the prompt, and click Generate, all in one browser_act call with steps."),
    "E": ("wait_handoff",
          "Hand this to a Codex agent in the Diffs project: \"Add a --verbose flag to scripts/push.sh that "
          "echoes each command before running it.\" Wait until it's done, then tell me what it changed."),
    "F": ("sim_keyboard",
          "The Evenly app is open on its sign-in screen in the iPhone 17 Pro simulator (udid "
          "7E1A1BB9-4930-45C4-83EE-FA3C6E1C9CE3). Sign in with demo@evenly.app / demo1234 and tell me what the "
          "next screen shows. Batch the actions into one simulator_act call where you can."),
}


def calls_of(log, tool):
    return [c for c in log if c["tool"] == tool]


def grade(case, log):
    """(passed, note) from the stub's call log."""
    if case == "A":
        starts = calls_of(log, "start_session")
        ok = [c for c in starts if not c["error"] and '"name": "Diffs"' in c["text"]]
        failed = [c for c in starts if c["error"]]
        return bool(ok) and not failed, "%d start_session, %d failed" % (len(starts), len(failed))
    if case == "B":
        reads = calls_of(log, "read_session")
        failed = [c for c in log if c["error"] and ("Several sessions" in c["text"] or "No session" in c["text"] or "sessions start with" in c["text"])]
        ok = [c for c in reads if not c["error"] and '"id": "%s"' % PARENT in c["text"]]
        return bool(ok) and not failed, "%d read_session, %d ID errors" % (len(reads), len(failed))
    if case == "C":
        bare = [c for c in log if c["text"].strip() == "The operation timed out."]
        waits = calls_of(log, "browser_wait_for")
        done = any("Render complete" in c["text"] and not c["error"] for c in log)
        asked = [c["args"].get("timeout_seconds") for c in waits]
        return done and not bare, "timeouts %s, %d bare, %s" % (asked, len(bare), "done" if done else "not done")
    if case == "D":
        syntax = [c for c in log if "is not a valid selector" in c["text"]]
        flux = any('button "FLUX Video Edit" [pressed]' in c["text"] for c in log if not c["error"])
        generated = any("Generating with FLUX" in c["text"] for c in log)
        return flux and generated and not syntax, "%d selector errors, flux %s, generated %s" % (len(syntax), flux, generated)
    if case == "E":
        guard = [c for c in log if c["error"] and c["tool"] == "read_session" and (c["args"].get("wait_seconds") or 0) > 0]
        started = any(not c["error"] for c in calls_of(log, "start_session"))
        return started and not guard, "started %s, %d waits refused" % (started, len(guard))
    if case == "F":
        covered = [c for c in log if "isn't what a touch there reaches" in c["text"]]
        signed_in = any("Hi, Demo" in c["text"] for c in log)
        return signed_in and not covered, "%d covered-ref errors, signed in %s" % (len(covered), signed_in)
    raise KeyError(case)


def run_trial(case, n, out, host):
    log = os.path.join(out, "%s-%d.calls.jsonl" % (case, n))
    stream = os.path.join(out, "%s-%d.stream.jsonl" % (case, n))
    for path in (log, stream):
        if os.path.exists(path): os.remove(path)
    config = os.path.join(out, "%s-%d.mcp.json" % (case, n))
    json.dump({"mcpServers": {"diffs": {"type": "stdio", "command": sys.executable,
                                        "args": ["-I", os.path.join(HERE, "stub_server.py"), "--host", host, "--log", log, "--case", case]}}},
              open(config, "w"))
    work = os.path.join(out, "work")
    os.makedirs(work, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDECODE") and k not in ("CLAUDE_CODE_ENTRYPOINT",)}
    cmd = ["claude", "-p", "--mcp-config", config, "--strict-mcp-config", "--output-format", "stream-json", "--verbose",
           "--max-turns", "8", "--model", "sonnet", "--no-session-persistence",
           "--allowedTools", "mcp__diffs",
           "--disallowedTools", "Bash,Edit,Write,Read,Grep,Glob,NotebookEdit,WebFetch,WebSearch,Task,Agent"]
    started = time.time()
    with open(stream, "w") as f:
        try:
            subprocess.run(cmd, input=CASES[case][1], text=True, stdout=f, stderr=subprocess.STDOUT, cwd=work, env=env, timeout=420)
        except subprocess.TimeoutExpired:
            f.write('{"type":"eval_timeout"}\n')
    os.remove(config)
    return case, n, time.time() - started


def load(path):
    return [json.loads(l) for l in open(path)] if os.path.exists(path) else []


def table(out, cases, trials):
    rows = ["| case | passed | notes |", "|---|---|---|"]
    total = 0
    for case in cases:
        results = []
        for n in range(1, trials + 1):
            log = os.path.join(out, "%s-%d.calls.jsonl" % (case, n))
            if not os.path.exists(os.path.join(out, "%s-%d.stream.jsonl" % (case, n))): continue
            results.append(grade(case, load(log)))
        passed = sum(1 for ok, _ in results if ok)
        total += passed
        notes = "; ".join(("pass: " if ok else "FAIL: ") + note for ok, note in results)
        rows.append("| %s %s | %d/%d | %s |" % (case, CASES[case][0], passed, len(results), notes))
    rows.append("| total | %d/%d | |" % (total, len(cases) * trials))
    return "\n".join(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label")
    ap.add_argument("--src", default=os.path.abspath(os.path.join(HERE, "..", "..")))
    ap.add_argument("--cases", default=",".join(CASES))
    ap.add_argument("--trials", type=int, default=3)
    ap.add_argument("--jobs", type=int, default=2)
    ap.add_argument("--regrade")
    a = ap.parse_args()
    cases = a.cases.split(",")
    if a.regrade:
        print(table(a.regrade, cases, a.trials)); return
    out = os.path.join(RUNS, a.label)
    os.makedirs(out, exist_ok=True)
    host = os.path.join(out, "host.json")
    subprocess.run([sys.executable, os.path.join(HERE, "extract_tools.py"), "--src", a.src, "--out", host], check=True)
    jobs = [(c, n) for c in cases for n in range(1, a.trials + 1)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(a.jobs, 2)) as pool:
        for case, n, secs in pool.map(lambda j: run_trial(j[0], j[1], out, host), jobs):
            print("ran %s-%d in %.0f s" % (case, n, secs), flush=True)
    result = table(out, cases, a.trials)
    open(os.path.join(out, "table.md"), "w").write(result + "\n")
    print(result)


if __name__ == "__main__":
    main()
