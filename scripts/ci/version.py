#!/usr/bin/env python3
"""Resolve Witch Launcher versions.

Scheme
------
  base           MAJOR.MINOR.PATCH from Natives/Info.plist
  beta build     <base>-dev-build.<N>
  stable build   <major+1>.0.0

Bumps (highest wins, based on commits since the latest dev-build-<N> tag):
  feat:          MINOR + 1, PATCH = 0
  fix:           PATCH + 1
  merge to main  MAJOR + 1, MINOR = 0, PATCH = 0

CI build numbers come from the highest `dev-build-<N>` git tag.  Local
builds keep their own counter in `.dev-build-local` (never pushed) and only
read the tag to stay ahead of CI.  The first CI build has no tag yet, so it
does not bump the base version; it simply starts at `-dev-build.1`.
"""
from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import shlex
import subprocess
import sys
from pathlib import Path

DEV_TAG_RE = re.compile(r"^dev-build-(\d+)$")
VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
FEAT_RE = re.compile(r"^feat(?:\([^)]*\))?!?:\s*", re.IGNORECASE)
FIX_RE = re.compile(r"^fix(?:\([^)]*\))?!?:\s*", re.IGNORECASE)
VERSION_COMMIT_RE = re.compile(r"^chore\(version\):", re.IGNORECASE)

LOCAL_COUNTER = ".dev-build-local"
PLIST_PATH = "Natives/Info.plist"


def fail(message: str) -> None:
    print(f"version: {message}", file=sys.stderr)
    raise SystemExit(1)


def git(root: Path, *args: str, check: bool = False) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(
            ["git", "-C", str(root), *args],
            check=check,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
    except FileNotFoundError:
        fail("git not found")


def git_out(root: Path, *args: str) -> str | None:
    proc = git(root, *args)
    if proc.returncode != 0:
        return None
    return proc.stdout.strip()


def git_show(root: Path, ref: str, path: str = PLIST_PATH) -> bytes | None:
    proc = subprocess.run(
        ["git", "-C", str(root), "show", f"{ref}:{path}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    if proc.returncode != 0:
        return None
    return proc.stdout


def fetch_origin(root: Path) -> None:
    tags = git(root, "fetch", "--tags", "--force", "origin")
    branches = git(
        root,
        "fetch",
        "--force",
        "origin",
        "+refs/heads/beta:refs/remotes/origin/beta",
        "+refs/heads/main:refs/remotes/origin/main",
    )
    if tags.returncode != 0 or branches.returncode != 0:
        print(
            "version: warning: git fetch origin failed; using local refs/tags",
            file=sys.stderr,
        )


def parse_plist(data: bytes) -> str:
    try:
        plist = plistlib.loads(data)
    except Exception as exc:  # noqa: BLE001 - surface a readable error
        fail(f"cannot parse {PLIST_PATH}: {exc}")
    version = str(plist.get("CFBundleShortVersionString", "")).strip()
    if not VERSION_RE.match(version):
        fail(f"invalid CFBundleShortVersionString in {PLIST_PATH}: {version!r}")
    return version


def working_tree_version(root: Path) -> str:
    path = root / PLIST_PATH
    if not path.is_file():
        fail(f"missing {path}")
    return parse_plist(path.read_bytes())


def ref_version(root: Path, ref: str) -> str | None:
    data = git_show(root, ref)
    if data is None:
        return None
    return parse_plist(data)


def latest_dev_tag(root: Path) -> int:
    out = git_out(root, "tag", "--list", "dev-build-*") or ""
    latest = 0
    for line in out.splitlines():
        match = DEV_TAG_RE.match(line.strip())
        if match:
            latest = max(latest, int(match.group(1)))
    return latest


def dev_tag_at_head(root: Path) -> int:
    """Highest dev-build tag pointing at HEAD (idempotent workflow re-runs)."""
    out = git_out(root, "tag", "--points-at", "HEAD", "--list", "dev-build-*") or ""
    latest = 0
    for line in out.splitlines():
        match = DEV_TAG_RE.match(line.strip())
        if match:
            latest = max(latest, int(match.group(1)))
    return latest


def dev_tag_metadata(root: Path, number: int) -> dict[str, str]:
    """Read app_version / next_base_version stored in an annotated dev tag."""
    out = (
        git_out(
            root,
            "tag",
            "--list",
            "--format=%(contents)",
            f"dev-build-{number}",
        )
        or ""
    )
    meta: dict[str, str] = {}
    for line in out.splitlines():
        key, sep, value = line.partition("=")
        if sep and value.strip():
            meta[key.strip()] = value.strip()
    return meta


def end_ref(root: Path, prefer_beta: bool) -> str:
    if prefer_beta and git_out(root, "rev-parse", "--verify", "--quiet", "origin/beta"):
        return "origin/beta"
    return "HEAD"


def commit_subjects(root: Path, start: str, end: str) -> list[str]:
    if not start:
        return []
    out = git_out(root, "log", "--format=%s", f"{start}..{end}")
    if out is None:
        return []
    subjects = []
    for line in out.splitlines():
        subject = line.strip()
        if subject and not VERSION_COMMIT_RE.match(subject):
            subjects.append(subject)
    return subjects


def bump_version(base: str, mode: str, subjects: list[str]) -> tuple[str, str]:
    match = VERSION_RE.match(base)
    assert match is not None
    major, minor, patch = (int(part) for part in match.groups())

    if mode == "ci-main":
        return f"{major + 1}.0.0", "major"
    if any(FEAT_RE.match(subject) for subject in subjects):
        return f"{major}.{minor + 1}.0", "minor"
    if any(FIX_RE.match(subject) for subject in subjects):
        return f"{major}.{minor}.{patch + 1}", "patch"
    return base, "none"


def main_base_version(root: Path) -> str:
    # The first parent is main before a beta -> main merge.  Using it avoids
    # treating the beta branch version (which the merge may bring over) as the
    # stable version, so every merge bumps the stable major line exactly once.
    # Non-merge commits (direct push / manual dispatch) use their own plist.
    parents = git_out(root, "rev-list", "--parents", "-n", "1", "HEAD")
    if parents:
        parts = parents.split()
        if len(parts) >= 3:
            version = ref_version(root, parts[1])
            if version:
                return version
    return working_tree_version(root)


def next_local_build(root: Path, latest_tag: int, dry_run: bool) -> int:
    path = root / LOCAL_COUNTER
    stored = 0
    if path.is_file():
        try:
            stored = int(path.read_text(encoding="utf-8").strip())
        except ValueError:
            stored = 0
    number = max(latest_tag, stored) + 1
    if not dry_run:
        path.write_text(f"{number}\n", encoding="utf-8")
    return number


def resolve(
    root: Path,
    mode: str,
    fetch: bool,
    dry_run: bool,
    bump_override: str = "auto",
) -> dict[str, str]:
    if fetch:
        fetch_origin(root)

    if mode == "ci-main":
        if bump_override == "none":
            base = ref_version(root, "origin/main") or working_tree_version(root)
            next_base, bump = base, "none"
        else:
            base = main_base_version(root)
            next_base, bump = bump_version(base, mode, [])
            # A workflow re-run after the bump commit was pushed must reuse the
            # already-published stable version instead of bumping twice.
            if ref_version(root, "origin/main") == next_base:
                bump = "none"
        return {
            "base_version": base,
            "next_base_version": next_base,
            "app_version": next_base,
            "build_number": next_base,
            "latest_tag": "",
            "bump": bump,
        }

    if mode == "local":
        base = ref_version(root, "origin/beta") or working_tree_version(root)
        end = end_ref(root, prefer_beta=True)
    else:
        base = working_tree_version(root)
        end = "HEAD"

    if mode == "ci-beta":
        existing = dev_tag_at_head(root)
        if existing:
            tag = f"dev-build-{existing}"
            meta = dev_tag_metadata(root, existing)
            next_base = meta.get("next_base_version", base)
            app_version = meta.get("app_version", f"{base}-dev-build.{existing}")
            return {
                "base_version": base,
                "next_base_version": next_base,
                "app_version": app_version,
                "build_number": str(existing),
                "latest_tag": tag,
                "bump": "none",
            }

    latest = latest_dev_tag(root)
    start = f"dev-build-{latest}" if latest else ""
    subjects = commit_subjects(root, start, end)
    next_base, bump = bump_version(base, mode, subjects)

    if mode == "local":
        build_number = next_local_build(root, latest, dry_run)
    else:
        build_number = latest + 1

    return {
        "base_version": base,
        "next_base_version": next_base,
        "app_version": f"{next_base}-dev-build.{build_number}",
        "build_number": str(build_number),
        "latest_tag": start,
        "bump": bump,
    }


def emit(result: dict[str, str], args: argparse.Namespace) -> None:
    if args.field:
        key = args.field.strip().lower().replace("-", "_")
        if key not in result:
            fail(f"unknown field {args.field!r}; choose from {', '.join(result)}")
        print(result[key])
        return

    if args.json:
        print(json.dumps(result, indent=2, sort_keys=True))
        return

    if args.shell:
        print(f"APP_VERSION={shlex.quote(result['app_version'])}")
        print(f"BUILD_NUMBER={shlex.quote(result['build_number'])}")
        return

    lines = [f"{key.upper()}={value}" for key, value in result.items()]
    if args.github_output:
        output = os.environ.get("GITHUB_OUTPUT")
        if output:
            with open(output, "a", encoding="utf-8") as handle:
                handle.write("\n".join(lines) + "\n")
    print("\n".join(lines))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        choices=("ci-beta", "ci-main", "local"),
        default="ci-beta",
        help="which branch/build is being resolved (default: ci-beta)",
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[2],
        help="repository root (default: two levels above this script)",
    )
    parser.add_argument(
        "--no-fetch",
        action="store_true",
        help="do not run git fetch (CI checkouts already contain tags)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="do not write the local build counter",
    )
    parser.add_argument(
        "--bump",
        choices=("auto", "major", "none"),
        default="auto",
        help="ci-main bump override (default: auto = major)",
    )
    parser.add_argument("--field", help="print only this output field")
    parser.add_argument("--json", action="store_true", help="print JSON")
    parser.add_argument(
        "--shell",
        action="store_true",
        help="print APP_VERSION/BUILD_NUMBER shell assignments",
    )
    parser.add_argument(
        "--github-output",
        action="store_true",
        help="append KEY=VALUE lines to $GITHUB_OUTPUT",
    )
    args = parser.parse_args()

    result = resolve(
        args.root.resolve(),
        args.mode,
        not args.no_fetch,
        args.dry_run,
        args.bump,
    )
    emit(result, args)
    return 0


if __name__ == "__main__":
    sys.exit(main())
