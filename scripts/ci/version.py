#!/usr/bin/env python3
"""Resolve Witch Launcher versions.

Scheme
------
  base           MAJOR.MINOR.PATCH from Natives/Info.plist
  GitHub build   <base> (plain; the CI bumps the base)
  local build    <base>-dev-build-<N>

Bumps (highest wins, based on commits since the latest beta marker tag):
  feat:          MINOR + 1, PATCH = 0
  fix:           PATCH + 1
  merge to main  MAJOR + 1, MINOR = 0, PATCH = 0

CI beta builds use a rolling `beta-latest` annotated tag to remember the last
built commit and the version metadata.  The released version itself is plain
`X.Y.Z`; the `-dev-build-<N>` suffix is only produced by local builds.  Local
builds keep their own base + counter in `.dev-build-local`; the counter resets
to 0 when the GitHub base version changes, so the next local build is 1.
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

VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
FEAT_RE = re.compile(r"^feat(?:\([^)]*\))?!?:\s*", re.IGNORECASE)
FIX_RE = re.compile(r"^fix(?:\([^)]*\))?!?:\s*", re.IGNORECASE)
VERSION_COMMIT_RE = re.compile(r"^chore\(version\):", re.IGNORECASE)

LOCAL_STATE = ".dev-build-local"
BETA_MARKER_TAG = "beta-latest"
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


def tag_exists(root: Path, tag: str) -> bool:
    return git_out(root, "rev-parse", "--verify", "--quiet", f"refs/tags/{tag}") is not None


def tag_at_head(root: Path, tag: str) -> bool:
    out = git_out(root, "tag", "--points-at", "HEAD", "--list", tag) or ""
    return tag in out.splitlines()


def tag_commit(root: Path, tag: str) -> str | None:
    if not tag_exists(root, tag):
        return None
    return git_out(root, "rev-list", "-n", "1", tag)


def tag_metadata(root: Path, tag: str) -> dict[str, str]:
    """Read app_version / next_base_version / bump from an annotated tag."""
    out = git_out(root, "tag", "--list", "--format=%(contents)", tag) or ""
    meta: dict[str, str] = {}
    for line in out.splitlines():
        key, sep, value = line.partition("=")
        if sep and value.strip():
            meta[key.strip()] = value.strip()
    return meta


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


def read_local_state(root: Path) -> tuple[str, int]:
    path = root / LOCAL_STATE
    if not path.is_file():
        return "", 0
    text = path.read_text(encoding="utf-8").strip()
    base = ""
    counter = 0
    structured = False
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if not sep:
            continue
        structured = True
        key = key.strip()
        value = value.strip()
        if key == "base":
            base = value
        elif key == "counter":
            try:
                counter = int(value)
            except ValueError:
                counter = 0
    if not structured:
        # Legacy single-integer counter.  Its base is unknown, so the next
        # build resets to 0 and increments to 1.
        try:
            counter = int(text)
        except ValueError:
            counter = 0
    return base, counter


def write_local_state(root: Path, base: str, counter: int) -> None:
    (root / LOCAL_STATE).write_text(
        f"base={base}\ncounter={counter}\n", encoding="utf-8"
    )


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
            published = ref_version(root, "origin/main") or ref_version(root, "HEAD")
            if published == next_base:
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
        stored_base, stored_counter = read_local_state(root)
        if stored_base != base:
            stored_counter = 0
        number = stored_counter + 1
        if not dry_run:
            write_local_state(root, base, number)
        return {
            "base_version": base,
            "next_base_version": base,
            "app_version": f"{base}-dev-build-{number}",
            "build_number": str(number),
            "latest_tag": "",
            "bump": "none",
        }

    # ci-beta: publish a plain version; the marker tag only tracks CI state.
    base = working_tree_version(root)
    marker = tag_commit(root, BETA_MARKER_TAG)
    if marker and tag_at_head(root, BETA_MARKER_TAG):
        meta = tag_metadata(root, BETA_MARKER_TAG)
        next_base = meta.get("next_base_version", base)
        app_version = meta.get("app_version", next_base)
        bump = "none"
    else:
        subjects = commit_subjects(root, marker or "", "HEAD")
        next_base, bump = bump_version(base, mode, subjects)
        app_version = next_base
    return {
        "base_version": base,
        "next_base_version": next_base,
        "app_version": app_version,
        "build_number": app_version,
        "latest_tag": BETA_MARKER_TAG if tag_exists(root, BETA_MARKER_TAG) else "",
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
