#!/usr/bin/env python3
"""Measure Firstpick through real keys and redisplay in an isolated terminal Emacs."""

import argparse
import errno
import fcntl
import json
import math
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import struct
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
EVENT = re.compile(rb"\x1b\]777;firstpick;([^\x07]+)\x07")
SGR = re.compile(rb"\x1b\[[0-9;]*m")
PHASES = ("page", "input", "delivery-start", "delivery", "exit")


def terminal_read(fd, deadline):
    if not select.select([fd], [], [], max(0, deadline - time.monotonic()))[0]:
        raise TimeoutError("Terminal deadline exceeded")
    try:
        return os.read(fd, 65536)
    except OSError as err:
        if err.errno != errno.EIO:
            raise
        return b""


def validate(record, scenario, size, cache_size):
    generation = 2 if scenario == "edited" else 1
    if (record["scenario"] != scenario or record["count"] != size
            or record["page-count"] != cache_size or record["generation"] != generation):
        raise RuntimeError(f"Unexpected {scenario} record: {record}")
    phases = record["phases"]
    if tuple(phases) != PHASES:
        raise RuntimeError(f"{scenario}: missing or unordered phase measurements")
    previous = {"ms": 0, "gc-count": 0, "gc-ms": 0}
    for phase in PHASES:
        for field in previous:
            value = phases[phase][field]
            if (type(value) not in (int, float) or not math.isfinite(value)
                    or value < previous[field] or (field == "gc-count" and type(value) is not int)):
                raise RuntimeError(f"{scenario}/{phase}: invalid {field}")
            previous[field] = value


def run(args, emacs, home):
    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.chdir(home)
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 120, 0, 0))
            env = dict(os.environ, HOME=home, TERM="vt100",
                       FIRSTPICK_PER_QUERY=str(int(args.query)),
                       FIRSTPICK_INTERACTION_SIZE=str(args.size))
            env.pop("EMACSLOADPATH", None)
            os.execve(emacs, [emacs, "-Q", "-nw", "-l", str(args.library),
                              "-l", str(ROOT / "test/bench-interaction.el")], env)
        finally:
            os._exit(127)
    output = b""

    def expect(stage):
        nonlocal output
        deadline = time.monotonic() + args.timeout
        while time.monotonic() < deadline:
            match = EVENT.search(output)
            if match:
                event = json.loads(match[1])
                if event["stage"] != stage:
                    raise RuntimeError(f"Expected {stage}, received {event['stage']}")
                visible, output = output[:match.start()], output[match.end():]
                return event["data"], visible
            try:
                chunk = terminal_read(fd, deadline)
            except TimeoutError:
                break
            if not chunk:
                break
            output = (output + chunk)[-65536:]
        raise RuntimeError(f"Missing terminal stage {stage}: {output[-1800:]!r}")

    try:
        settings, _ = expect("ready")
        if args.size <= settings["cache-size"]:
            raise RuntimeError("Source size must exceed the first-page size")
        records = []
        for scenario in ["first", *(["warm"] * args.samples), "edited"]:
            if scenario == "edited":
                os.write(fd, b"\x03e")
                expect("edited")
            timings = {}
            for stage, keys in (("page", b"\x03j"), ("input", b"Z"),
                                ("delivery", b"\x03p"), ("exit", b"\r")):
                if stage == "delivery" and args.query:
                    expect("requested")
                start = time.monotonic()
                os.write(fd, keys)
                _, visible = expect(stage)
                timings[stage] = 1000 * (time.monotonic() - start)
                visible = SGR.sub(b"", visible).replace(b"\x00", b"")
                if stage == "page" and (b"Pick:" not in visible or b"Item-" not in visible):
                    raise RuntimeError(f"{scenario}: first page lacked visible candidates: {visible!r}")
                if stage == "delivery" and scenario != "warm" and b"[Matched]" not in visible:
                    raise RuntimeError(f"{scenario}: PTY lacked the match update: {visible!r}")
            record, _ = expect("record")
            validate(record, scenario, args.size, settings["cache-size"])
            record["terminal-ms"] = timings
            records.append(record)
        os.write(fd, b"\x18\x03")
        deadline = time.monotonic() + args.timeout
        while terminal_read(fd, deadline):
            if time.monotonic() >= deadline:
                raise TimeoutError("Terminal Emacs did not exit")
        _, status = os.waitpid(pid, 0)
        pid = None
        if status:
            raise RuntimeError(f"Terminal Emacs wait status {status}")
        return dict(settings, size=args.size, query=args.query, samples=records)
    finally:
        os.close(fd)
        if pid is not None:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)


def positive(value):
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("must be a positive integer")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--emacs", default="emacs")
    parser.add_argument("--library", type=Path, default=ROOT / "firstpick.el")
    parser.add_argument("--query", action="store_true", help="deliver only prefix matches")
    parser.add_argument("--size", type=positive, default=1000)
    parser.add_argument("--samples", type=positive, default=5, help="warm repeats")
    parser.add_argument("--timeout", type=positive, default=30, help="seconds per terminal stage")
    args = parser.parse_args()
    emacs = shutil.which(os.path.expanduser(args.emacs))
    if not emacs:
        parser.error("--emacs executable was not found")
    args.library = args.library.expanduser().resolve()
    if not args.library.is_file():
        parser.error("--library file was not found")
    with tempfile.TemporaryDirectory(prefix="firstpick-interaction-") as home:
        print(json.dumps(run(args, os.path.abspath(emacs), home), indent=2))


if __name__ == "__main__":
    main()
