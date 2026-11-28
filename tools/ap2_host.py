"""Drive Autopilot 2.0 from the server host through its inbox files.

Usage:
  python tools/ap2_host.py <computer folder> send "<command>" [...]
  python tools/ap2_host.py <computer folder> status
  python tools/ap2_host.py <computer folder> log

<computer folder> is the computer's directory in the world save
(computercraft/computer/<id>). Commands use terminal syntax ('hover',
'alt 510', 'rec on'). The flight loop reads the inbox about once a second;
'send' waits for the replies in /ap2_host.log and prints them.
"""
import os
import pathlib
import sys
import time


def send(folder, lines, timeout=10.0):
    inbox = folder / "ap2_host.in"
    # A command file still waiting would be overwritten: give the computer
    # up to 3 s to take it.
    wait = time.monotonic() + 3.0
    while inbox.exists():
        if time.monotonic() >= wait:
            print("inbox not consumed: is the computer running?")
            return 1
        time.sleep(0.1)
    log = folder / "ap2_host.log"
    before = log.stat().st_size if log.exists() else 0
    tmp = folder / "ap2_host.in.tmp"
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, inbox)
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        size = log.stat().st_size if log.exists() else 0
        if size < before:
            before = 0  # the computer started a new log
        if size > before:
            with open(log, encoding="utf-8", errors="replace") as f:
                f.seek(before)
                got = [ln for ln in f.read().splitlines() if ln.strip()]
            if len(got) >= len(lines):
                print("\n".join(got))
                return 0
        time.sleep(0.25)
    print("no reply: is the computer on and running Autopilot 2.0?")
    return 1


def main():
    folder = pathlib.Path(sys.argv[1])
    action = sys.argv[2]
    if action == "send":
        return send(folder, sys.argv[3:])
    name = {"status": "ap2_host.status", "log": "ap2_host.log"}[action]
    path = folder / name
    # The computer replaces these files while writing them: try again briefly.
    for _ in range(3):
        if path.exists():
            try:
                print(path.read_text(encoding="utf-8", errors="replace"))
                return 0
            except FileNotFoundError:
                pass
        time.sleep(0.05)
    print(f"no {name} yet")
    return 0


if __name__ == "__main__":
    sys.exit(main())
