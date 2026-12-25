#!/usr/bin/env python3
"""Parallel build dashboard for the Witch Makefile."""

from __future__ import annotations

import argparse
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import unicodedata
from collections import deque
from pathlib import Path

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
JOB_FLAGS_RE = re.compile(
    r"(?:^|\s)(?:-j\s*\d*|--jobs(?:\s+\d+|=\d+)?(?=\s|$)|--jobserver-(?:auth|fds)=\S+)"
)
GNU_VERSION_RE = re.compile(r"GNU Make (\d+)\.(\d+)")

RESET = "\x1b[0m"
BOLD = "\x1b[1m"
DIM = "\x1b[2m"
RED = "\x1b[31m"
GREEN = "\x1b[32m"
YELLOW = "\x1b[33m"
MAGENTA = "\x1b[35m"

STATUS_COLORS = {
    "running": YELLOW,
    "failed": RED,
    "done": GREEN,
    "skipped": MAGENTA,
    "queued": DIM,
}
STATUS_LABELS = {
    "running": "RUN",
    "failed": "FAIL",
    "done": "OK",
    "skipped": "SKIP",
    "queued": "WAIT",
}

STATE_LOCK = threading.Lock()
PRINT_LOCK = threading.Lock()
INTERRUPTED = threading.Event()


def strip_ansi(text):
    return ANSI_RE.sub("", text)


def char_width(ch):
    if unicodedata.combining(ch):
        return 0
    if unicodedata.east_asian_width(ch) in ("W", "F"):
        return 2
    return 1


def text_width(text):
    return sum(char_width(ch) for ch in text)


def truncate(text, width):
    if width <= 0:
        return ""
    out = []
    used = 0
    for ch in text:
        width_ch = char_width(ch)
        if used + width_ch > width:
            break
        out.append(ch)
        used += width_ch
    return "".join(out)


def pad(text, width):
    text = truncate(text, width)
    return text + " " * max(0, width - text_width(text))


def fmt_duration(seconds):
    if seconds is None:
        return "--:--"
    seconds = max(0, int(seconds))
    if seconds >= 3600:
        return f"{seconds // 3600}:{(seconds % 3600) // 60:02d}:{seconds % 60:02d}"
    return f"{seconds // 60:02d}:{seconds % 60:02d}"


def strip_job_flags(value):
    value = JOB_FLAGS_RE.sub(" ", value)
    return re.sub(r"\s+", " ", value).strip()


def clean_env():
    env = os.environ.copy()
    env["MAKEFLAGS"] = strip_job_flags(env.get("MAKEFLAGS", ""))
    env.pop("MFLAGS", None)
    return env


def make_version(path):
    try:
        proc = subprocess.run(
            [path, "--version"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=5,
        )
    except Exception:
        return None
    match = GNU_VERSION_RE.search(proc.stdout)
    if not match:
        return None
    return (int(match.group(1)), int(match.group(2)))


def pick_make(explicit):
    if explicit:
        return [explicit]
    candidates = []
    for candidate in (
        os.environ.get("MAKE"),
        "gmake",
        "make",
        "/opt/homebrew/bin/gmake",
        "/usr/local/opt/make/bin/gmake",
    ):
        if not candidate:
            continue
        path = candidate if os.sep in candidate else shutil.which(candidate)
        if path and path not in candidates:
            candidates.append(path)
    fallback = None
    for path in candidates:
        version = make_version(path)
        if version and version >= (4, 0):
            return [path]
        if fallback is None and version:
            fallback = [path]
    return fallback or [shutil.which("make") or "make"]


class Job:
    def __init__(self, name, deps):
        self.name = name
        self.deps = list(deps)
        self.status = "queued"
        self.lines = deque(maxlen=400)
        self.started = None
        self.finished = None
        self.returncode = None
        self.proc = None
        self.log_path = None

    def duration(self):
        if self.started is None:
            return None
        end = self.finished if self.finished is not None else time.monotonic()
        return end - self.started


def load_graph(make_cmd, root):
    proc = subprocess.run(
        [*make_cmd, "-s", "--no-print-directory", "graph"],
        cwd=str(root),
        env=clean_env(),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        errors="replace",
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr or "")
        raise SystemExit(f"failed to read the build graph (exit {proc.returncode})")

    graph = {}
    order = []

    def ensure(name):
        if name not in graph:
            graph[name] = Job(name, [])
            order.append(name)
        return graph[name]

    for raw in proc.stdout.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or ":" not in line:
            continue
        name, _, deps_text = line.partition(":")
        name = name.strip()
        if not name:
            continue
        job = ensure(name)
        for dep in deps_text.split():
            if dep not in job.deps:
                job.deps.append(dep)
            ensure(dep)
    return graph, order


def closure(graph, roots):
    needed = set()
    stack = list(roots)
    while stack:
        name = stack.pop()
        if name in needed:
            continue
        if name not in graph:
            raise SystemExit(f"unknown build target: {name}")
        needed.add(name)
        stack.extend(graph[name].deps)
    return needed


def detect_cycles(graph, needed):
    visiting = set()
    visited = set()
    stack = []

    def visit(name):
        if name in visited:
            return
        if name in visiting:
            cycle = " -> ".join(stack[stack.index(name):] + [name])
            raise SystemExit(f"dependency cycle: {cycle}")
        visiting.add(name)
        stack.append(name)
        for dep in graph[name].deps:
            if dep in needed:
                visit(dep)
        stack.pop()
        visiting.remove(name)
        visited.add(name)

    for name in needed:
        visit(name)


class Renderer:
    def __init__(self, build):
        self.build = build
        self.color = sys.stdout.isatty() and not os.environ.get("NO_COLOR")
        self.entered = False

    def c(self, code, text):
        if not self.color:
            return text
        return code + text + RESET

    def enter(self):
        if self.entered:
            return
        sys.stdout.write("\x1b[?1049h\x1b[?25l\x1b[2J\x1b[H")
        sys.stdout.flush()
        self.entered = True

    def leave(self):
        if not self.entered:
            return
        sys.stdout.write("\x1b[?25h\x1b[?1049l")
        sys.stdout.flush()
        self.entered = False

    def snapshot(self):
        with STATE_LOCK:
            items = []
            for name in self.build.order:
                if name not in self.build.jobs:
                    continue
                job = self.build.jobs[name]
                items.append(
                    (
                        name,
                        job.status,
                        job.duration(),
                        job.returncode,
                        list(job.lines)[-4:],
                    )
                )
        priority = {
            "running": 0,
            "failed": 1,
            "queued": 2,
            "done": 3,
            "skipped": 4,
        }
        items.sort(
            key=lambda item: (
                priority.get(item[1], 5),
                self.build.order_index.get(item[0], 0),
            )
        )
        return items

    def render_cell(self, item, cell_w, cell_h):
        name, status, duration, _returncode, lines = item
        inner_w = max(1, cell_w - 2)
        color = STATUS_COLORS.get(status, "")
        label = STATUS_LABELS.get(status, status.upper())
        right = f"{label} {fmt_duration(duration)}"
        name_w = max(0, inner_w - text_width(right) - 2)
        title = " " + pad(name, name_w) + right + " "
        title = pad(title, inner_w)

        log_count = max(0, cell_h - 3)
        shown = lines[-log_count:] if log_count else []
        while len(shown) < log_count:
            shown.insert(0, "")
        if log_count and not any(shown):
            if status == "running":
                shown[-1] = "starting..."
            elif status == "queued":
                shown[-1] = "waiting"

        cell = [
            "┌" + "─" * inner_w + "┐",
            "│" + self.c(color, title) + "│",
        ]
        for line in shown:
            cell.append("│" + pad(" " + line, inner_w) + "│")
        cell.append("└" + "─" * inner_w + "┘")
        return cell

    def render(self):
        width, height = shutil.get_terminal_size((100, 30))
        width = max(40, width)
        height = max(12, height)

        items = self.snapshot()
        counts = {}
        for item in items:
            counts[item[1]] = counts.get(item[1], 0) + 1
        total = self.build.total
        done = (
            counts.get("done", 0)
            + counts.get("failed", 0)
            + counts.get("skipped", 0)
        )
        elapsed = time.monotonic() - self.build.start_time

        bar_width = max(10, min(30, width // 3))
        filled = int(bar_width * done / max(1, total))
        bar = "█" * filled + "░" * (bar_width - filled)
        header = (
            f"{self.build.args.title}  [{bar}]  {done}/{total}  "
            f"{counts.get('running', 0)} running  "
            f"{counts.get('failed', 0)} failed  {fmt_duration(elapsed)}"
        )

        header_h = 2
        footer_h = 2
        cell_h = 5 if height >= 32 else 4
        min_cell_w = 30
        cols = max(1, min(4, (width + 1) // (min_cell_w + 1)))
        rows = max(1, (height - header_h - footer_h) // cell_h)
        per_page = cols * rows
        visible = items[:per_page]
        hidden = len(items) - len(visible)
        cell_w = max(20, (width - (cols - 1)) // cols)

        out = [self.c(BOLD, header[:width]), ""]
        for row in range(rows):
            chunk = visible[row * cols:(row + 1) * cols]
            if not chunk:
                break
            cells = [self.render_cell(item, cell_w, cell_h) for item in chunk]
            for line_index in range(cell_h):
                out.append(" ".join(cell[line_index] for cell in cells))

        while len(out) < height - footer_h:
            out.append("")

        footer = f"logs: {self.build.log_dir}  ·  Ctrl-C to abort"
        if hidden:
            footer += f"  ·  +{hidden} hidden"
        out.append("")
        out.append(self.c(DIM, footer[:width]))

        sys.stdout.write("\x1b[H" + "\n".join(out[:height]) + "\x1b[J")
        sys.stdout.flush()


class Build:
    def __init__(self, graph, order, needed, args, make_cmd, root):
        self.graph = graph
        self.order = order
        self.needed = needed
        self.args = args
        self.make_cmd = make_cmd
        self.root = root
        self.jobs = {name: graph[name] for name in needed}
        self.order_index = {name: index for index, name in enumerate(order)}
        self.remaining = {
            name: set(self.jobs[name].deps) for name in needed
        }
        self.dependents = {name: [] for name in needed}
        for name in needed:
            for dep in self.jobs[name].deps:
                self.dependents[dep].append(name)
        self.ready = [
            name
            for name in order
            if name in needed and not self.remaining[name]
        ]
        self.running = {}
        self.completed = queue.Queue()
        self.stop_scheduling = False
        self.terminated = False
        self.total = len(needed)
        self.start_time = time.monotonic()
        self.log_dir = Path(args.log_dir).resolve()
        self.log_dir.mkdir(parents=True, exist_ok=True)
        self.inner_jobs = self.compute_inner_jobs()

    def compute_inner_jobs(self):
        if self.args.inner_jobs != "auto":
            return max(1, int(self.args.inner_jobs))
        parallel = max(1, min(self.args.jobs, len(self.needed)))
        return max(1, (os.cpu_count() or 4) // parallel)

    def done_count(self):
        with STATE_LOCK:
            return sum(
                1
                for job in self.jobs.values()
                if job.status in ("done", "failed", "skipped")
            )

    def launch(self, name):
        job = self.jobs[name]
        with STATE_LOCK:
            job.status = "running"
            job.started = time.monotonic()
        if not self.args.tui:
            with PRINT_LOCK:
                print(
                    f"[{self.done_count() + 1}/{self.total}] start  {name}",
                    flush=True,
                )
        thread = threading.Thread(
            target=self.worker, args=(job, self.inner_jobs), daemon=True
        )
        self.running[name] = thread
        thread.start()

    def worker(self, job, inner):
        env = clean_env()
        env["DASHBOARD_SKIP_DEPS"] = "1"
        env["NO_COLOR"] = "1"
        env["CLICOLOR"] = "0"
        env["JOBS"] = str(inner)
        cmd = [
            *self.make_cmd,
            "--no-print-directory",
            "-j1",
            f"JOBS={inner}",
            job.name,
        ]
        job.log_path = self.log_dir / f"{job.name}.log"
        returncode = 1
        try:
            with open(
                job.log_path, "w", encoding="utf-8", errors="replace"
            ) as log:
                proc = subprocess.Popen(
                    cmd,
                    cwd=str(self.root),
                    env=env,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    errors="replace",
                    bufsize=1,
                    start_new_session=True,
                )
                with STATE_LOCK:
                    job.proc = proc
                assert proc.stdout is not None
                for raw in proc.stdout:
                    line = raw.rsplit("\r", 1)[-1].rstrip("\n")
                    line = strip_ansi(line)
                    line = CONTROL_RE.sub("", line).replace("\t", "    ")
                    with STATE_LOCK:
                        job.lines.append(line)
                    log.write(line + "\n")
                    log.flush()
                    if self.args.stream and not self.args.tui:
                        with PRINT_LOCK:
                            print(f"[{job.name}] {line}", flush=True)
                returncode = proc.wait()
        except FileNotFoundError:
            returncode = 127
            with STATE_LOCK:
                job.lines.append(f"make not found: {self.make_cmd[0]}")
        except Exception as exc:
            returncode = 1
            with STATE_LOCK:
                job.lines.append(f"failed to start: {exc}")
        with STATE_LOCK:
            job.returncode = returncode
            job.finished = time.monotonic()
            job.status = "done" if returncode == 0 else "failed"
            job.proc = None
        self.completed.put(job.name)

    def terminate_all(self):
        if self.terminated:
            return
        self.terminated = True
        with STATE_LOCK:
            procs = [
                job.proc
                for job in self.jobs.values()
                if job.proc is not None
            ]
        for proc in procs:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except Exception:
                pass

    def finish_pending(self):
        with STATE_LOCK:
            changed = True
            while changed:
                changed = False
                for name, job in self.jobs.items():
                    if job.status != "queued":
                        continue
                    if any(
                        self.jobs[dep].status in ("failed", "skipped")
                        for dep in job.deps
                    ):
                        job.status = "skipped"
                        changed = True
            if self.stop_scheduling or INTERRUPTED.is_set():
                for job in self.jobs.values():
                    if job.status == "queued":
                        job.status = "skipped"

    def print_event(self, name):
        job = self.jobs[name]
        if job.status == "done":
            print(
                f"[{self.done_count()}/{self.total}] done   {name} "
                f"({fmt_duration(job.duration())})",
                flush=True,
            )
        else:
            print(
                f"[{self.done_count()}/{self.total}] FAILED {name} "
                f"(exit {job.returncode})",
                flush=True,
            )

    def run(self):
        tui = self.args.tui
        renderer = Renderer(self)
        if tui:
            renderer.enter()
        last_render = 0.0
        try:
            while True:
                if INTERRUPTED.is_set():
                    self.stop_scheduling = True
                    self.terminate_all()

                while (
                    self.ready
                    and len(self.running) < self.args.jobs
                    and not self.stop_scheduling
                ):
                    self.launch(self.ready.pop(0))

                if not self.running and (
                    not self.ready or self.stop_scheduling
                ):
                    break

                try:
                    name = self.completed.get(timeout=0.1)
                except queue.Empty:
                    name = None

                if name is not None:
                    self.running.pop(name, None)
                    job = self.jobs[name]
                    if job.status == "failed":
                        if not self.args.keep_going:
                            self.stop_scheduling = True
                    else:
                        for dependent in self.dependents[name]:
                            self.remaining[dependent].discard(name)
                            if (
                                not self.remaining[dependent]
                                and self.jobs[dependent].status == "queued"
                            ):
                                self.ready.append(dependent)
                        self.ready.sort(
                            key=lambda item: self.order_index.get(item, 0)
                        )

                now = time.monotonic()
                if tui:
                    if now - last_render >= 0.1:
                        renderer.render()
                        last_render = now
                elif name is not None:
                    self.print_event(name)
        finally:
            if self.running:
                self.terminate_all()
            if tui:
                renderer.leave()

        self.finish_pending()
        return self.summary()

    def summary(self):
        elapsed = time.monotonic() - self.start_time
        counts = {}
        for job in self.jobs.values():
            counts[job.status] = counts.get(job.status, 0) + 1

        print()
        print(f"{self.args.title} finished in {fmt_duration(elapsed)}")
        print(
            f"  {counts.get('done', 0)} ok, "
            f"{counts.get('failed', 0)} failed, "
            f"{counts.get('skipped', 0)} skipped"
        )
        for name in self.order:
            if name not in self.jobs:
                continue
            job = self.jobs[name]
            label = STATUS_LABELS.get(job.status, job.status.upper())
            print(f"  {label:<5} {name:<20} {fmt_duration(job.duration())}")
        print(f"Logs: {self.log_dir}")

        failed = [
            name
            for name in self.order
            if name in self.jobs and self.jobs[name].status == "failed"
        ]
        for name in failed:
            job = self.jobs[name]
            print()
            print(f"===== {name} (exit {job.returncode}) =====")
            for line in list(job.lines)[-80:]:
                print(line)

        if INTERRUPTED.is_set():
            return 130
        if counts.get("failed", 0) or counts.get("skipped", 0):
            return 1
        return 0


def parse_args(argv):
    script_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Parallel build dashboard for the Witch Makefile."
    )
    parser.add_argument("targets", nargs="*", default=["package", "dsym"])
    parser.add_argument("--root", default=str(script_root))
    parser.add_argument("--title", default="Witch build")
    parser.add_argument("--make", dest="make_bin")
    parser.add_argument("--jobs", default=str(os.cpu_count() or 4))
    parser.add_argument("--inner-jobs", default="auto")
    parser.add_argument("--log-dir")
    parser.add_argument("--plain", action="store_true")
    parser.add_argument("--tui", action="store_true")
    parser.add_argument("--stream", action="store_true")
    parser.add_argument("--keep-going", action="store_true")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args(argv)

    jobs_value = str(args.jobs).strip().lower()
    if jobs_value in ("all", "0"):
        args.jobs = 0
    else:
        try:
            args.jobs = int(jobs_value)
        except ValueError:
            parser.error("--jobs must be a positive integer or 'all'")
        if args.jobs < 1:
            parser.error("--jobs must be a positive integer or 'all'")
    if args.inner_jobs != "auto":
        try:
            value = int(args.inner_jobs)
        except ValueError:
            parser.error("--inner-jobs must be 'auto' or an integer")
        if value < 1:
            parser.error("--inner-jobs must be >= 1")
        args.inner_jobs = str(value)
    if args.tui and args.plain:
        parser.error("--tui and --plain are mutually exclusive")
    if args.log_dir is None:
        args.log_dir = str(
            Path(args.root) / "Natives" / "build" / "logs"
        )
    args.tui = args.tui or (
        sys.stdout.isatty() and not args.plain
    )
    return args


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    root = Path(args.root).resolve()
    make_cmd = pick_make(args.make_bin)
    graph, order = load_graph(make_cmd, root)

    if args.list:
        for name in order:
            deps = " ".join(graph[name].deps)
            print(f"{name}: {deps}".rstrip())
        return 0

    roots = []
    for target in args.targets:
        if target == "all":
            roots.extend(["package", "dsym"])
        else:
            roots.append(target)
    needed = closure(graph, roots)
    detect_cycles(graph, needed)
    if args.jobs == 0:
        args.jobs = max(1, len(needed))
    install_signals()
    build = Build(graph, order, needed, args, make_cmd, root)

    if not args.tui:
        print(
            f"{args.title}: {len(needed)} jobs, {args.jobs} parallel, "
            f"{build.inner_jobs} threads/job",
            flush=True,
        )
        print(f"Logs: {build.log_dir}", flush=True)

    return build.run()


def install_signals():
    def handler(_signum, _frame):
        INTERRUPTED.set()

    signal.signal(signal.SIGINT, handler)
    signal.signal(signal.SIGTERM, handler)


if __name__ == "__main__":
    sys.exit(main())
