"""Dispatch-only App Store release for iOS and the Mac. Run with --check for a read-only preflight."""

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import subprocess
import time

APP = "6765783787"
IOS_CONFIG = Path("iOSVersion.xcconfig")
PROJECT = Path("Diffs.xcodeproj/project.pbxproj")
LIVE_STATES = {"READY_FOR_DISTRIBUTION", "READY_FOR_SALE"}
DRAFT_STATES = {"PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"}


@dataclass(frozen=True)
class Platform:
    name: str
    id: str
    workflow: str


IOS = Platform("iOS", "IOS", "C63774B1-D535-4C3F-A98E-9FFFB470CAAA")
MAC = Platform("Mac", "MAC_OS", "f6a59ecc-2b9f-4ea2-9f2d-ddd47ea4c690")


def asc(*args):
    return json.loads(subprocess.check_output(["asc", *args, "--output", "json"]))


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def latest_version(platform):
    return asc("versions", "list", "--app", APP, "--platform", platform.id, "--latest")["items"][0]


def version_state(attrs):
    return attrs.get("appVersionState") or attrs.get("appStoreState")


def number(version):
    return tuple(map(int, version.split(".")))


def ios_version(latest):
    """A draft's version, else the project's when it's ahead of the live one, else the next patch."""
    match = re.fullmatch(r"MARKETING_VERSION = (\d+\.\d+\.\d+)", IOS_CONFIG.read_text().strip())
    if not match:
        raise SystemExit(f"Expected MARKETING_VERSION = X.Y.Z in {IOS_CONFIG}")
    version = latest["versionString"]
    if version_state(latest) in DRAFT_STATES:
        return version
    if number(match[1]) > number(version):
        return match[1]
    major, minor, patch = number(version)
    return f"{major}.{minor}.{patch + 1}"


def mac_version(latest):
    """The project's version, which the Sparkle release raises. None once it's live."""
    versions = set(re.findall(r"MARKETING_VERSION = ([\d.]+);", PROJECT.read_text()))
    if len(versions) != 1:
        raise SystemExit(f"Expected one MARKETING_VERSION in {PROJECT}, found {sorted(versions)}")
    version = versions.pop()
    if version_state(latest) in LIVE_STATES and number(version) <= number(latest["versionString"]):
        return None
    return version


def choose_versions():
    """What to release. A platform with a review under way is left alone."""
    chosen = {}
    for platform, choose in ((IOS, ios_version), (MAC, mac_version)):
        latest = latest_version(platform)["attributes"]
        state = version_state(latest)
        version = choose(latest) if state in LIVE_STATES | DRAFT_STATES else None
        if version:
            chosen[platform] = version
        else:
            print(f"::warning::Skipping {platform.name}: {latest['versionString']} is {state}", flush=True)
    if not chosen:
        raise SystemExit("Nothing to release.")
    return chosen


def cloud_run(platform, sha):
    runs = asc("xcode-cloud", "build-runs", "--workflow-id", platform.workflow, "--sort=-number", "--limit", "30")
    for run in runs["data"]:
        attrs = run["attributes"]
        if (attrs.get("sourceCommit") or {}).get("commitSha") == sha:
            if attrs["executionProgress"] != "COMPLETE" or attrs.get("completionStatus") == "SUCCEEDED":
                return run["id"]
            break
    return asc("xcode-cloud", "run", "--workflow-id", platform.workflow, "--branch", "main")["buildRunId"]


def wait_for_archive(run_id, sha):
    print(f"Xcode Cloud run {run_id}, expected commit {sha}", flush=True)
    run = asc("xcode-cloud", "status", "--run-id", run_id, "--wait", "--timeout", "150m",
              "--poll-interval", "60s")
    commit = (run.get("sourceCommit") or {}).get("commitSha")
    if commit != sha:
        raise SystemExit(f"Xcode Cloud reported commit {commit}, expected {sha}")
    if run.get("completionStatus") != "SUCCEEDED":
        raise SystemExit(f"Unsuccessful archive: {run.get('completionStatus')}")


def wait_for_build(platform, run_id, version):
    # The uploaded build can appear after the Cloud run completes.
    for _ in range(20):
        builds = asc("xcode-cloud", "build-runs", "builds", "--run-id", run_id)["data"]
        if builds:
            break
        time.sleep(30)
    if len(builds) != 1:
        raise SystemExit(f"Expected one uploaded {platform.name} build for run {run_id}, found {len(builds)}")
    build_id = builds[0]["id"]
    asc("builds", "wait", "--build-id", build_id, "--fail-on-invalid", "--timeout", "1h")
    result = asc("builds", "info", "--build-id", build_id, "--include", "preReleaseVersion,app")
    attrs = result["data"]["attributes"]
    included = {item["type"]: item for item in result["included"]}
    pre = included["preReleaseVersions"]["attributes"]
    if (included["apps"]["id"] != APP or pre["platform"] != platform.id or pre["version"] != version
            or attrs["processingState"] != "VALID" or attrs["expired"]
            or attrs["buildAudienceType"] != "APP_STORE_ELIGIBLE"):
        raise SystemExit("Unexpected app, platform, version or ineligible build")
    return build_id, attrs["version"]


def submit(platform, version, build_id):
    target = latest_version(platform)
    latest = target["attributes"]
    if latest["versionString"] != version:
        if version_state(latest) in DRAFT_STATES:
            # A Mac draft from before a Sparkle release raised the project's version.
            asc("versions", "update", "--version-id", target["id"], "--version", version)
        elif version_state(latest) in LIVE_STATES:
            asc("versions", "create", "--app", APP, "--platform", platform.id, "--version", version,
                "--copy-metadata-from", latest["versionString"], "--copyright", latest["copyright"],
                "--release-type", latest["releaseType"])
        else:
            raise SystemExit("Another version is pending. Leaving it untouched.")
        target = latest_version(platform)
    draft = target["attributes"]
    if draft["versionString"] != version or version_state(draft) not in DRAFT_STATES:
        raise SystemExit(f"Expected an editable draft of {platform.name} {version}. Check App Store Connect.")
    args = ("review", "submit", "--app", APP, "--platform", platform.id,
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
            print(f"{platform.name} {version} submission {sub_id} is {state}")
            return
        time.sleep(10)
    raise SystemExit(f"Check submission {sub_id} in App Store Connect. Last state was {state}")


def release(platform, version, sha, run_id):
    wait_for_archive(run_id, sha)
    build_id, build = wait_for_build(platform, run_id, version)
    print(f"{platform.name} {version} build {build} ({build_id}) is valid", flush=True)
    if platform is IOS:
        # Manual Sparkle releases check the host protocol at the actual iOS source commit.
        git("push", "origin", f"{sha}:refs/tags/ios/{version}-{build}")
    submit(platform, version, build_id)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if not args.check and (os.getenv("GITHUB_EVENT_NAME") != "workflow_dispatch"
                           or os.getenv("GITHUB_REF") != "refs/heads/main"
                           or os.getenv("GITHUB_REPOSITORY") != "SilverMarcs/Diffs"):
        parser.error("Use the App Store release workflow on main or --check")
    versions = choose_versions()
    for platform, version in versions.items():
        asc("xcode-cloud", "build-runs", "--workflow-id", platform.workflow, "--limit", "1")
        print(f"Selected {platform.name} {version} for Xcode Cloud workflow {platform.workflow}", flush=True)
    if args.check:
        return

    # Only touch the shared iOS setting. Sparkle checks project.pbxproj for concurrent edits.
    contents = f"MARKETING_VERSION = {versions[IOS]}\n" if IOS in versions else IOS_CONFIG.read_text()
    if IOS_CONFIG.read_text() != contents:
        IOS_CONFIG.write_text(contents)
        git("commit", "-m", f"Release iOS {versions[IOS]}", "--", str(IOS_CONFIG))
        git("push", "origin", "HEAD:main")
    sha = git("rev-parse", "HEAD")
    # Both archive the same commit, before a Sparkle release can move main.
    runs = {platform: cloud_run(platform, sha) for platform in versions}
    failed = []
    for platform, run_id in runs.items():
        try:
            release(platform, versions[platform], sha, run_id)
        except (SystemExit, subprocess.CalledProcessError) as error:
            print(f"::error::{platform.name}: {error}", flush=True)
            failed.append(platform.name)
    if failed:
        raise SystemExit(f"Not submitted: {', '.join(failed)}")


if __name__ == "__main__":
    main()
