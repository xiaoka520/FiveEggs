"""Plan releases from Xcode app version changes."""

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


def plan(before, head):
    if not before:
        # A manual run builds the current version without creating a release.
        return [{"commit": head, "version": version_at(head)}]
    if set(before) == {"0"}:
        # A newly created branch has no previous version to release.
        return []

    commits = git("rev-list", "--first-parent", "--reverse", f"{before}..{head}").splitlines()
    # Keep the last commit of each version, including fixes before a bump.
    last_commit = {version_at(before): before}
    for commit in commits:
        last_commit[version_at(commit)] = commit
    last_commit.pop(version_at(head), None)
    return [
        {"version": version, "commit": commit}
        for version, commit in last_commit.items()
    ]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before")
    parser.add_argument("head")
    args = parser.parse_args()
    print(json.dumps(plan(args.before, args.head), separators=(",", ":")))
