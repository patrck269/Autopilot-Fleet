"""Drive Autopilot 4.0 from the server host through its inbox files.

Usage:
  python tools/host.py <computer folder> send "<command>" [...]
  python tools/host.py <computer folder> status
  python tools/host.py <computer folder> log

<computer folder> is the computer's directory in the world save
(computercraft/computer/<id>). Commands use terminal syntax ('hover',
'alt 510', 'rec on'). The flight loop reads the inbox about once a second;
'send' waits for the replies in /ap_host.log and prints them.
"""
import os
import pathlib
import sys
import time


def send(folder, lines, timeout=10.0):
    inbox = folder / "ap_host.in"
    # An inbox still waiting from an earlier send means the flight loop is
    # not reading it: writing over it would lose those commands.
    end = time.monotonic() + 3.0
    while inbox.exists():
        if time.monotonic() >= end:
            print("inbox not consumed: is the computer running?")
            return 1
        time.sleep(0.1)
    log = folder / "ap_host.log"
    before = log.stat().st_size if log.exists() else 0
    tmp = folder / "ap_host.in.tmp"
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, inbox)
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        size = log.stat().st_size if log.exists() else 0
        if size < before:
            # The computer started the log afresh (host.log_max).
            before = 0
        if size > before:
            with open(log, encoding="utf-8", errors="replace") as f:
                f.seek(before)
                got = [ln for ln in f.read().splitlines() if ln.strip()]
            if len(got) >= len(lines):
                print("\n".join(got))
                return 0
        time.sleep(0.25)
    print("no reply: is the computer on and running Autopilot 4.0?")
    return 1


def read_file(path):
    """The file's text, or None. A save replaces the file in two steps, so a
    missing file is tried again a few times."""
    for attempt in range(3):
        try:
            return path.read_text(encoding="utf-8", errors="replace")
        except FileNotFoundError:
            if attempt < 2:
                time.sleep(0.05)
    return None


def main():
    folder = pathlib.Path(sys.argv[1])
    action = sys.argv[2]
    if action == "send":
        return send(folder, sys.argv[3:])
    name = {"status": "ap_host.status", "log": "ap_host.log"}[action]
    text = read_file(folder / name)
    print(text if text is not None else f"no {name} yet")
    return 0


if __name__ == "__main__":
    sys.exit(main())
