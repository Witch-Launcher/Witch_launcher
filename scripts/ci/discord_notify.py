#!/usr/bin/env python3
"""
Send Witch release notes to a Discord webhook using Discord markdown.

Reads the same RELEASE_NOTES.md generated for the GitHub Release (--notes-file)
and posts it as Discord embed description(s), converting GitHub-only markdown
such as "[!NOTE]" alerts. Falls back to a compact commit summary when no notes
file is available.

Stdlib only (urllib). No third-party deps.

Usage:
  python3 scripts/ci/discord_notify.py \
    --webhook-url "$DISCORD_WEBHOOK_URL" \
    --notes-file RELEASE_NOTES.md \
    --version 0.0.2-beta.429536e-20260926-b42 \
    --channel pre-release --branch beta \
    --repo Witch-Launcher/Witch_launcher \
    --sha <full-sha> --pusher Ynnyny \
    --status success --run-url https://... \
    --release-url https://github.com/.../releases/tag/pre-release
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timezone

CHANGES_LIMIT = 8
SUBJECT_MAX = 110
EMBED_DESCRIPTION_LIMIT = 4000
EMBED_TITLE_LIMIT = 256
MAX_NOTE_MESSAGES = 10
STATUS_TEXT = {
    "success": "New build published",
    "cancelled": "Build cancelled — previous build still live",
}
FAILED_TEXT = "Build failed — no new build published"
PREFIX_RE = re.compile(r"^(\w+)(\([^)]*\))?!?:\s*")
ALERT_RE = re.compile(r"(?m)^>\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$")
ALERT_TITLES = {
    "NOTE": "Note",
    "TIP": "Tip",
    "IMPORTANT": "Important",
    "WARNING": "Warning",
    "CAUTION": "Caution",
}


def run(cmd):
    try:
        return subprocess.check_output(cmd, stderr=subprocess.DEVNULL).decode("utf-8", "replace").strip()
    except Exception:
        return ""


def collect_commits(before, sha, n=CHANGES_LIMIT):
    fmt = "%s%x1e"
    rng = None
    if before and re.fullmatch(r"[0-9a-f]{4,40}", before or "") and before != sha:
        try:
            subprocess.check_output(["git", "cat-file", "-e", before], stderr=subprocess.DEVNULL)
            rng = f"{before}..{sha}"
        except subprocess.CalledProcessError:
            rng = None
    raw = run(["git", "log", f"--pretty=format:{fmt}", rng] if rng else ["git", "log", f"--pretty=format:{fmt}", f"-{n}"])
    items = []
    for rec in raw.split("\x1e"):
        subject = re.sub(r"\s+", " ", rec.strip())
        if not subject:
            continue
        subject = PREFIX_RE.sub("", subject).strip() or subject
        if len(subject) > SUBJECT_MAX:
            subject = subject[: SUBJECT_MAX - 1].rstrip() + "…"
        items.append(subject)
    return items


def discord_markdown(text):
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = ALERT_RE.sub(lambda m: "> **%s**" % ALERT_TITLES[m.group(1)], text)
    return text.strip()


def split_markdown(text, limit=EMBED_DESCRIPTION_LIMIT):
    chunks = []
    lines = []
    size = 0
    for line in text.split("\n"):
        if len(line) > limit:
            if lines:
                chunks.append("\n".join(lines))
                lines = []
                size = 0
            for start in range(0, len(line), limit):
                chunks.append(line[start:start + limit])
            continue
        extra = len(line) + (1 if lines else 0)
        if lines and size + extra > limit:
            chunks.append("\n".join(lines))
            lines = [line]
            size = len(line)
        else:
            lines.append(line)
            size += extra
    if lines:
        chunks.append("\n".join(lines))
    return [chunk for chunk in chunks if chunk.strip()]


def release_title(args):
    channel = (args.channel or "").lower()
    if channel in ("release", "stable", "main", "master"):
        name = "Witch Launcher Stable"
    elif channel in ("pre-release", "beta", "dev"):
        name = "Witch Launcher Beta"
    else:
        name = "Witch Launcher"
    title = f"{name} {args.version}".strip()
    return title[:EMBED_TITLE_LIMIT]


def notes_title_and_body(notes):
    text = discord_markdown(notes)
    lines = text.split("\n")
    title = ""
    if lines and re.match(r"^#\s+\S", lines[0].strip()):
        title = lines[0].strip()[1:].strip()[:EMBED_TITLE_LIMIT]
        lines = lines[1:]
        while lines and not lines[0].strip():
            lines = lines[1:]
    return title, "\n".join(lines).strip()


def build_notes_payloads(args, notes, footer, timestamp):
    title, body = notes_title_and_body(notes)
    if not body:
        return []
    title = title or release_title(args)
    chunks = split_markdown(body)
    if not chunks:
        return []
    if len(chunks) > MAX_NOTE_MESSAGES:
        chunks = chunks[:MAX_NOTE_MESSAGES]
        if args.release_url:
            chunks[-1] += f"\n\n… [See full changelog]({args.release_url})"
    payloads = []
    total = len(chunks)
    for index, chunk in enumerate(chunks):
        embed = {
            "title": title if index == 0 else f"{title} ({index + 1}/{total})",
            "description": chunk,
            "color": 0x2ECC71,
        }
        if index == 0:
            embed["timestamp"] = timestamp
        page_footer = footer
        if total > 1:
            page_footer = f"{footer} · {index + 1}/{total}"
        embed["footer"] = {"text": page_footer[:2048]}
        payloads.append({
            "username": "Witch Release Bot",
            "allowed_mentions": {"parse": []},
            "embeds": [embed],
        })
    return payloads


def build_fallback_payloads(args, footer, timestamp):
    ok = args.status == "success"
    color = 0x2ECC71 if ok else (0xF1C40F if args.status == "cancelled" else 0xE74C3C)
    short_sha = (args.sha or "")[:7]
    title = str(args.version)[:EMBED_TITLE_LIMIT]

    lines = []
    if ok:
        lines.append(f"`{args.branch}` · `{short_sha}`")
        commits = collect_commits(args.before, args.sha or "HEAD")
        if commits:
            lines.append("")
            lines.extend(f"• {c}" for c in commits)
            lines.append("")
        if args.release_url:
            lines.append(f"**[Download build]({args.release_url})**")
    elif args.status == "cancelled":
        lines.append(STATUS_TEXT["cancelled"])
    else:
        lines.append(FAILED_TEXT)
        if args.run_url:
            lines.append(f"[Workflow log]({args.run_url})")
    description = "\n".join(lines)[:EMBED_DESCRIPTION_LIMIT] or " "

    return [{
        "username": "Witch Release Bot",
        "allowed_mentions": {"parse": []},
        "embeds": [{
            "title": title,
            "description": description,
            "color": color,
            "timestamp": timestamp,
            "footer": {"text": footer[:2048]},
        }],
    }]


def build_payloads(args, notes):
    timestamp = datetime.now(timezone.utc).isoformat()
    footer = (args.repo or "Witch Release Bot") + " · automated"
    if args.status == "success" and notes:
        payloads = build_notes_payloads(args, notes, footer, timestamp)
        if payloads:
            return payloads
    return build_fallback_payloads(args, footer, timestamp)


def send_payload(webhook_url, payload):
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        webhook_url,
        data=data,
        headers={"Content-Type": "application/json", "User-Agent": "Witch-Release-Bot/1.0"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.status


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--webhook-url", default=os.environ.get("DISCORD_WEBHOOK_URL", ""))
    ap.add_argument("--version", default="0.0.2")
    ap.add_argument("--channel", default="pre-release")
    ap.add_argument("--branch", default="beta")
    ap.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    ap.add_argument("--sha", default=os.environ.get("GITHUB_SHA", ""))
    ap.add_argument("--before", default=os.environ.get("GITHUB_EVENT_BEFORE", ""))
    ap.add_argument("--pusher", default="")
    ap.add_argument("--status", default="success")
    ap.add_argument("--run-url", default="")
    ap.add_argument("--release-url", default="")
    ap.add_argument("--notes-file", default="")
    ap.add_argument("--artifacts-dir", default="")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if not args.webhook_url and not args.dry_run:
        print("DISCORD_WEBHOOK_URL is empty — skipping Discord notification (not a failure).")
        return 0

    notes = ""
    if args.notes_file:
        try:
            with open(args.notes_file, encoding="utf-8") as handle:
                notes = handle.read().strip()
        except OSError as error:
            print(f"Cannot read release notes {args.notes_file}: {error}", file=sys.stderr)

    payloads = build_payloads(args, notes)
    if args.dry_run:
        for index, payload in enumerate(payloads):
            if index:
                print()
            print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    for index, payload in enumerate(payloads, 1):
        try:
            status = send_payload(args.webhook_url, payload)
            suffix = f" ({index}/{len(payloads)})" if len(payloads) > 1 else ""
            print(f"Discord webhook sent{suffix}: HTTP {status}")
        except Exception as error:
            print(f"Discord webhook failed (non-blocking): {error}", file=sys.stderr)
            return 0
        if index < len(payloads):
            time.sleep(0.5)
    return 0


if __name__ == "__main__":
    sys.exit(main())
