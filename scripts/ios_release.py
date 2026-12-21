"""Dispatch-only iOS release. Run with --check for a read-only preflight."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time

APP = "6765783787"
WORKFLOW = "C63774B1-D535-4C3F-A98E-9FFFB470CAAA"
CONFIG = Path("iOSVersion.xcconfig")
LIVE_STATES = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE"}
DRAFT_STATES = {"PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"}


def asc(*args):
    return json.loads(subprocess.check_output(["asc", *args, "--output", "json"]))


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def latest_version():
    return asc("versions", "list", "--app", APP, "--platform", "IOS", "--latest")["items"][0]


def version_state(attrs):
    return attrs.get("appVersionState") or attrs.get("appStoreState")


def choose_version(latest):
    match = re.fullmatch(r"MARKETING_VERSION = (\d+\.\d+\.\d+)", CONFIG.read_text().strip())
    if not match:
        raise SystemExit(f"Expected MARKETING_VERSION = X.Y.Z in {CONFIG}")
    current = match[1]
    state = version_state(latest)
    version = latest["versionString"]
    if state in DRAFT_STATES and version == current:
        return current
    if state not in LIVE_STATES:
        raise SystemExit(f"iOS {version} is {state}. Resolve it before starting another release.")
    major, minor, patch = map(int, version.split("."))
    if tuple(map(int, current.split("."))) > (major, minor, patch):
        return current
    return f"{major}.{minor}.{patch + 1}"


def cloud_run(sha, runs):
    for run in runs:
        attrs = run["attributes"]
        if (attrs.get("sourceCommit") or {}).get("commitSha") == sha:
            if attrs["executionProgress"] != "COMPLETE" or attrs.get("completionStatus") == "SUCCEEDED":
                return run["id"]
            break
    return asc("xcode-cloud", "run", "--workflow-id", WORKFLOW, "--branch", "main")["buildRunId"]


def wait_for_archive(run_id, sha):
    print(f"Xcode Cloud run {run_id}, expected commit {sha}", flush=True)
    run = asc("xcode-cloud", "status", "--run-id", run_id, "--wait", "--timeout", "150m",
              "--poll-interval", "60s")
    commit = (run.get("sourceCommit") or {}).get("commitSha")
    if commit != sha:
        raise SystemExit(f"Xcode Cloud reported commit {commit}, expected {sha}")
    if run.get("completionStatus") != "SUCCEEDED":
        raise SystemExit(f"Unsuccessful archive: {run.get('completionStatus')}")


def wait_for_build(run_id, version):
    # The uploaded build can appear after the Cloud run completes.
    for _ in range(20):
        builds = asc("xcode-cloud", "build-runs", "builds", "--run-id", run_id)["data"]
        if builds:
            break
        time.sleep(30)
    if len(builds) != 1:
        raise SystemExit(f"Expected one uploaded iOS build for run {run_id}, found {len(builds)}")
    build_id = builds[0]["id"]
    asc("builds", "wait", "--build-id", build_id, "--fail-on-invalid", "--timeout", "1h")
    result = asc("builds", "info", "--build-id", build_id, "--include", "preReleaseVersion,app")
    attrs = result["data"]["attributes"]
    included = {item["type"]: item for item in result["included"]}
    pre = included["preReleaseVersions"]["attributes"]
    if (included["apps"]["id"] != APP or pre["platform"] != "IOS" or pre["version"] != version
            or attrs["processingState"] != "VALID" or attrs["expired"]
            or attrs["buildAudienceType"] != "APP_STORE_ELIGIBLE"):
        raise SystemExit("Unexpected app, platform, version or ineligible build")
    return build_id, attrs["version"]


def submit(version, build_id):
    target = latest_version()
    latest = target["attributes"]
    if latest["versionString"] != version:
        if version_state(latest) not in LIVE_STATES:
            raise SystemExit("Another version is pending. Leaving it untouched.")
        asc("versions", "create", "--app", APP, "--platform", "IOS", "--version", version,
            "--copy-metadata-from", latest["versionString"], "--copyright", latest["copyright"],
            "--release-type", latest["releaseType"])
        target = latest_version()
    draft = target["attributes"]
    if draft["versionString"] != version or version_state(draft) not in DRAFT_STATES:
        raise SystemExit(f"Expected an editable draft of iOS {version}. Check App Store Connect.")
    args = ("review", "submit", "--app", APP, "--platform", "IOS",
            "--version-id", target["id"], "--build-id", build_id)
    preview = asc(*args, "--dry-run")
    if any(not item.get("named") for item in preview.get("reviewItems", [])):
        raise SystemExit("Review would include unrelated items")
    receipt = asc(*args, "--confirm")
    sub_id = receipt["submissionId"]
    for _ in range(30):
        sub = asc("review", "submissions", "view", "--id", sub_id,
                  "--include", "appStoreVersionForReview")["data"]
        state = sub["attributes"]["state"]
        linked = sub["relationships"]["appStoreVersionForReview"].get("data")
        if state in ("WAITING_FOR_REVIEW", "IN_REVIEW") and linked and linked["id"] == target["id"]:
            print(f"iOS {version} submission {sub_id} is {state}")
            return
        time.sleep(10)
    raise SystemExit(f"Check submission {sub_id} in App Store Connect. Last state was {state}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if not args.check and (os.getenv("GITHUB_EVENT_NAME") != "workflow_dispatch"
                           or os.getenv("GITHUB_REF") != "refs/heads/main"
                           or os.getenv("GITHUB_REPOSITORY") != "SilverMarcs/Atrium"):
        parser.error("Use the iOS release workflow on main or --check")
    version = choose_version(latest_version()["attributes"])
    runs = asc("xcode-cloud", "build-runs", "--workflow-id", WORKFLOW, "--sort=-number", "--limit", "30")["data"]
    print(f"Selected iOS {version} for Xcode Cloud workflow {WORKFLOW}", flush=True)
    if args.check:
        return

    # Only touch the shared iOS setting. Sparkle checks project.pbxproj for concurrent edits.
    contents = f"MARKETING_VERSION = {version}\n"
    if CONFIG.read_text() != contents:
        CONFIG.write_text(contents)
        git("commit", "-m", f"Release iOS {version}", "--", str(CONFIG))
        git("push", "origin", "HEAD:main")
    sha = git("rev-parse", "HEAD")
    run_id = cloud_run(sha, runs)
    wait_for_archive(run_id, sha)
    build_id, number = wait_for_build(run_id, version)
    print(f"iOS {version} build {number} ({build_id}) is valid", flush=True)
    # Manual Sparkle releases check the host protocol at the actual iOS source commit.
    git("push", "origin", f"{sha}:refs/tags/ios/{version}-{number}")
    submit(version, build_id)


if __name__ == "__main__":
    main()
