"""Plan releases from Xcode app version changes and write their commit notes."""

import argparse
import json
import re
import subprocess
from functools import cache

PROJECT = "FiveEggs.xcodeproj/project.xcproj"

# Xcode's project format allows comments and trailing commas outside strings.
JSONC_TOKEN = re.compile(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*[\s\S]*?\*/|,(?=\s*[}\]])')


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


@cache
def version_at(commit):
    project = git("show", f"{commit}:{PROJECT}")
    without_comments = JSONC_TOKEN.sub(
        lambda match: match[0] if match[0].startswith('"') or match[0] == "," else "",
        project,
    )
    data = json.loads(JSONC_TOKEN.sub(
        lambda match: match[0] if match[0].startswith('"') else "", without_comments
    ))
    app = next(target for target in data["targets"] if target["name"] == "FiveEggs")
    version = app.get("build-settings", {}).get("MARKETING_VERSION")
    if version is None:
        version = data["build-settings"]["MARKETING_VERSION"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version):
        raise ValueError(f"Invalid FiveEggs version at {commit}: {version!r}")
    return version


def previous_release(commit, current_version):
    """Find the commit where the currently released version was introduced."""
    for change in git("log", "--first-parent", "--format=%H", commit, "--", PROJECT).splitlines():
        parent = git("show", "-s", "--format=%P", change).split()
        if not parent or version_at(parent[0]) != current_version:
            return change
    raise ValueError(f"Could not find where version {current_version} started")


def plan(before, head):
    if not before or set(before) == {"0"}:
        # A manual run builds the current version without creating a release.
        return [{"commit": head, "version": version_at(head), "baseline": "", "previous_version": ""}]

    commits = git("rev-list", "--first-parent", "--reverse", f"{before}..{head}").splitlines()
    previous_version = version_at(before)
    releases = []
    baseline = None
    for commit in commits:
        version = version_at(commit)
        if version == previous_version:
            continue
        if baseline is None:
            baseline = previous_release(before, previous_version)
        releases.append({
            "version": version,
            "commit": commit,
            "baseline": baseline,
            "previous_version": previous_version,
        })
        baseline, previous_version = commit, version
    return releases


def notes(baseline, commit, previous_version, version, repository):
    if not baseline:
        raise ValueError("A previous release commit is required to generate update notes")

    print(f"## {previous_version} → {version}\n")
    print(f"[查看完整差异]({repository}/compare/{baseline}...{commit})\n")
    print("### 具体更新\n")
    for revision in git("log", "--reverse", "--no-merges", "--format=%H", f"{baseline}..{commit}").splitlines():
        subject, _, body = git("show", "-s", "--format=%s%n%b", revision).partition("\n")
        print(f"- {subject} ([`{revision[:8]}`]({repository}/commit/{revision}))")
        if body.strip():
            print()
            for line in body.strip().splitlines():
                print(f"  {line}" if line else "")
    print("\n构建产物是未签名的 iOS Release 归档，需签名后才能用于分发。")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    plan_command = commands.add_parser("plan")
    plan_command.add_argument("before")
    plan_command.add_argument("head")
    notes_command = commands.add_parser("notes")
    for argument in ("baseline", "commit", "previous_version", "version", "repository"):
        notes_command.add_argument(argument)
    args = parser.parse_args()
    if args.command == "plan":
        print(json.dumps(plan(args.before, args.head), separators=(",", ":")))
    else:
        notes(args.baseline, args.commit, args.previous_version, args.version, args.repository)
