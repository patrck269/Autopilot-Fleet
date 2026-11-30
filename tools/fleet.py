"""Manage the fleet's ship computers from the server host.

Usage (from the repo root):
  python tools/fleet.py list
  python tools/fleet.py status <ship>
  python tools/fleet.py deploy <ship>|--all [--force] [--wait MIN]
  python tools/fleet.py adopt <name>

Ships are the repo's ships/<name>.lua profiles; each lists its computers on
one line, `computers = { [12] = "both" }`. Settings live in the gitignored
tools/fleet.local.json:
  { "server_dir": "<Minecraft server folder>", "rcon_host": "<server address>" }
The world folder, RCON port and RCON password are read from
<server_dir>/server.properties every run.

list    every ship, its computers and roles, the installed VERSION and
        whether each computer is on (RCON `computercraft dump`; `?` when RCON
        cannot be reached).
status  sends `wp list` through each computer's host inbox and prints the
        reply and the status snapshot the flight loop writes.
deploy  installs the committed HEAD on a ship's computers: refuses a dirty
        tree; checks that the ship is not flying (--force skips the check,
        --wait MIN re-checks every 30 s for up to MIN minutes); shuts the
        computer down, archives its code and saves to
        <world>/computercraft/fleet-archive/<ship>/pre-<sha>[-n]/, replaces
        ap/ ap2/ ap3/ with `git archive HEAD ap startup.lua`, writes
        ap_ship.lua and ap/VERSION, byte-compares everything against git and
        turns the computer back on if it was on. Save files are never deleted.
        Exit 0 = all deployed, 2 = a ship was flying and was skipped,
        1 = an error.
adopt   copies a wizard-made draft profile (ap_ship.lua with `draft = true`)
        from its computer folder into ships/<name>.lua without the draft line.
"""
import argparse
import io
import json
import math
import pathlib
import re
import shutil
import socket
import struct
import subprocess
import sys
import tarfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
SETTINGS = ROOT / "tools" / "fleet.local.json"
COMPUTERS_RE = re.compile(r'\[(\d+)\]\s*=\s*"(\w+)"')
NAME_RE = re.compile(r'^\s*name\s*=\s*"([^"]*)"', re.M)
DRAFT_RE = re.compile(r"^\s*draft\s*=\s*true\s*,?\s*(--.*)?$")
SHIP_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")
CODE_DIRS = ("ap", "ap2", "ap3")
FLAVOURS = (("ap", "ap_"), ("ap3", "ap3_"), ("ap2", "ap2_"))
RECHECK = 30.0      # s between safe-state checks with --wait
OFF_TIMEOUT = 10.0  # s for a shut-down computer to report off
BOOT_TIMEOUT = 30.0  # s for a turned-on computer to answer `wp list`


class FleetError(Exception):
    """A failure that stops the current command (or ship) with a message."""


# --- settings, server.properties, ships -------------------------------------

def load_settings(path=SETTINGS):
    try:
        data = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise FleetError(f"missing {path}: create it with server_dir and rcon_host")
    for key in ("server_dir", "rcon_host"):
        if not isinstance(data.get(key), str) or not data[key]:
            raise FleetError(f"{path}: '{key}' must be a non-empty string")
    return data


def parse_properties(text):
    """Java-style key=value lines; comments and blank lines skipped."""
    props = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line[0] in "#!":
            continue
        key, sep, value = line.partition("=")
        if sep:
            props[key.strip()] = value.strip()
    return props


def read_server(server_dir):
    """World folder, RCON port and password from server.properties."""
    server_dir = pathlib.Path(server_dir)
    props = parse_properties((server_dir / "server.properties").read_text(encoding="utf-8", errors="replace"))
    world = server_dir / props.get("level-name", "world")
    try:
        port = int(props.get("rcon.port", "25575"))
    except ValueError:
        raise FleetError("server.properties: rcon.port is not a number")
    return world, port, props.get("rcon.password", "")


def parse_computers(text):
    """{id: role} from the profile's one-line `computers = { ... }`."""
    for line in text.splitlines():
        if re.match(r"^\s*computers\s*=", line):
            return {int(i): role for i, role in COMPUTERS_RE.findall(line)}
    return {}


def parse_ship(path):
    path = pathlib.Path(path)
    text = path.read_text(encoding="utf-8")
    m = NAME_RE.search(text)
    if not m:
        raise FleetError(f"{path.name}: no name = \"...\" line")
    if m.group(1) != path.stem:
        raise FleetError(f"{path.name}: name \"{m.group(1)}\" differs from the file name")
    computers = parse_computers(text)
    if not computers:
        raise FleetError(f"{path.name}: no computers")
    return {"name": m.group(1), "computers": computers, "path": path}


def load_ships(repo):
    return {s["name"]: s for s in (parse_ship(p) for p in sorted((pathlib.Path(repo) / "ships").glob("*.lua")))}


def deploy_order(computers):
    """Flight computers (flight/both) before command-only ones, by id."""
    return sorted(computers, key=lambda i: (computers[i] == "command", i))


def installed(folder):
    """(code dir, file prefix) of what is installed in a computer folder, or (None, None)."""
    folder = pathlib.Path(folder)
    for code, prefix in FLAVOURS:
        if (folder / code).is_dir():
            return code, prefix
    return None, None


def installed_version(folder):
    code, _ = installed(folder)
    if code is None:
        return None
    try:
        return (pathlib.Path(folder) / code / "VERSION").read_text(encoding="utf-8", errors="replace").strip() or None
    except OSError:
        return None


# --- RCON -------------------------------------------------------------------

class RconError(FleetError):
    pass


class Rcon:
    """Minecraft RCON client. The server sends a reply in chunks of at most
    4096 characters, one packet each, so a reply is complete at the first
    shorter packet (or when an exact multiple is followed by silence). The
    vanilla server handles only the first packet of each socket read, so no
    end-marker packet is sent after a command."""
    AUTH, COMMAND = 3, 2
    CHUNK = 4096

    def __init__(self, host, port, password, timeout=5.0):
        self.host, self.port, self.password, self.timeout = host, port, password, timeout
        self.sock = None
        self.next_id = 1

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self):
        if self.sock is not None:
            try:
                self.sock.close()
            finally:
                self.sock = None

    def _send(self, kind, body):
        rid = self.next_id
        self.next_id += 1
        data = body.encode("utf-8")
        self.sock.sendall(struct.pack("<iii", len(data) + 10, rid, kind) + data + b"\x00\x00")
        return rid

    def _recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise RconError("RCON connection closed")
            buf += chunk
        return buf

    def _recv(self):
        (length,) = struct.unpack("<i", self._recv_exact(4))
        if length < 10 or length > 1 << 20:
            raise RconError(f"RCON bad packet length {length}")
        data = self._recv_exact(length)
        rid, kind = struct.unpack("<ii", data[:8])
        return rid, kind, data[8:-2].decode("utf-8", errors="replace")

    def connect(self):
        if self.sock is not None:
            return
        try:
            self.sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
            rid = self._send(self.AUTH, self.password)
            while True:
                got, kind, _ = self._recv()
                if got == -1:
                    raise RconError("RCON authentication failed (wrong rcon.password)")
                if got == rid and kind == self.COMMAND:
                    return
        except RconError:
            self.close()
            raise
        except OSError as e:
            self.close()
            raise RconError(f"RCON {self.host}:{self.port} unreachable: {e}")

    def command(self, text):
        self.connect()
        try:
            rid = self._send(self.COMMAND, text)
            parts = []
            while True:
                try:
                    got, _, body = self._recv()
                except socket.timeout:
                    if parts:
                        return "".join(parts)
                    raise
                if got != rid:
                    continue
                parts.append(body)
                if len(body) < self.CHUNK:
                    return "".join(parts)
        except OSError as e:
            self.close()
            raise RconError(f"RCON command failed: {e}")


def parse_dump(text):
    """'on', 'off' or 'unloaded' from `computercraft dump #<id>`, else None.

    CC:Tweaked prints a two-column table, one row per field, header padded
    to the widest ("Instance UUID") plus one space, then "| ":
      Instance ID   | 7
      ...
      On            | Y
    The value is Y or N. RCON joins the rows with no separator, so only the
    padded "On" header followed by "| Y|N" is matched. A computer that is not
    loaded is reported as "No computers matching '#<id>'"."""
    if "No computers matching" in text or "computer.no_matching" in text:
        return "unloaded"
    m = re.search(r"On {2,}\| ([YN])", text)
    if not m:
        return None
    return "on" if m.group(1) == "Y" else "off"


def power(rcon, cid):
    return parse_dump(rcon.command(f"computercraft dump #{cid}"))


# --- textutils.serialize ----------------------------------------------------

_ESCAPES = {"a": "\a", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v",
            "\\": "\\", '"': '"', "'": "'", "\n": "\n"}
_NUMBER_RE = re.compile(r"-?(?:0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)(?:/-?\d+(?:\.\d*)?)?")
_WORD_RE = re.compile(r"-?[A-Za-z_][A-Za-z_0-9]*")
_KEY_RE = re.compile(r"([A-Za-z_][A-Za-z_0-9]*)\s*=(?!=)")


class LuaParseError(ValueError):
    pass


def parse_lua(text):
    """Python value of a textutils.serialize result: tables become dicts, or
    lists when every key is 1..n; nan/inf in any spelling ('0/0', '1/0',
    '-1/0', 'nan', '-nan', 'inf', '-inf')."""
    p = _LuaParser(text)
    value = p.value()
    p.skip()
    if p.i != len(p.s):
        raise LuaParseError(f"trailing text at {p.i}")
    return value


class _LuaParser:
    def __init__(self, s):
        self.s, self.i = s, 0

    def skip(self):
        s = self.s
        while self.i < len(s):
            if s[self.i].isspace():
                self.i += 1
            elif s.startswith("--", self.i):
                end = s.find("\n", self.i)
                self.i = len(s) if end < 0 else end + 1
            else:
                break

    def peek(self):
        self.skip()
        return self.s[self.i] if self.i < len(self.s) else ""

    def expect(self, ch):
        if self.peek() != ch:
            raise LuaParseError(f"expected '{ch}' at {self.i}")
        self.i += 1

    def value(self):
        ch = self.peek()
        if ch == "{":
            return self.table()
        if ch in "\"'":
            return self.string()
        m = _WORD_RE.match(self.s, self.i)
        if m and not _NUMBER_RE.match(self.s, self.i):
            word = m.group()
            self.i = m.end()
            consts = {"true": True, "false": False, "nil": None, "nan": math.nan, "-nan": math.nan,
                      "inf": math.inf, "-inf": -math.inf}
            if word not in consts:
                raise LuaParseError(f"unexpected '{word}'")
            return consts[word]
        m = _NUMBER_RE.match(self.s, self.i)
        if not m:
            raise LuaParseError(f"unexpected text at {self.i}")
        self.i = m.end()
        return _number(m.group())

    def string(self):
        s, quote = self.s, self.s[self.i]
        self.i += 1
        out = []
        while True:
            if self.i >= len(s):
                raise LuaParseError("unterminated string")
            ch = s[self.i]
            self.i += 1
            if ch == quote:
                return "".join(out)
            if ch != "\\":
                out.append(ch)
                continue
            esc = s[self.i] if self.i < len(s) else ""
            self.i += 1
            if esc in _ESCAPES:
                out.append(_ESCAPES[esc])
            elif esc == "\r":
                if s.startswith("\n", self.i):
                    self.i += 1
                out.append("\n")
            elif esc.isdigit():
                m = re.match(r"\d{1,3}", s[self.i - 1:])
                self.i += len(m.group()) - 1
                out.append(chr(int(m.group())))
            elif esc == "x":
                out.append(chr(int(s[self.i:self.i + 2], 16)))
                self.i += 2
            elif esc == "z":
                while self.i < len(s) and s[self.i].isspace():
                    self.i += 1
            elif esc == "u":
                end = s.index("}", self.i)
                out.append(chr(int(s[self.i + 1:end], 16)))
                self.i = end + 1
            else:
                raise LuaParseError(f"bad escape '\\{esc}'")

    def table(self):
        self.expect("{")
        items, n = {}, 0
        while self.peek() != "}":
            if self.peek() == "[":
                self.i += 1
                key = self.value()
                self.expect("]")
                self.expect("=")
                items[key] = self.value()
            else:
                m = _KEY_RE.match(self.s, self.i)
                if m:
                    self.i = m.end()
                    items[m.group(1)] = self.value()
                else:
                    n += 1
                    items[n] = self.value()
            if self.peek() in ",;":
                self.i += 1
            elif self.peek() != "}":
                raise LuaParseError(f"expected ',' or '}}' at {self.i}")
        self.i += 1
        if items and all(isinstance(k, int) for k in items) and sorted(items) == list(range(1, len(items) + 1)):
            return [items[k] for k in range(1, len(items) + 1)]
        return items


def _number(tok):
    if "/" in tok:
        a, b = (float(x) for x in tok.split("/"))
        if b == 0:
            return math.nan if a == 0 else math.copysign(math.inf, a)
        return a / b
    if re.match(r"-?0[xX]", tok):
        return int(tok, 16)
    value = float(tok)
    return int(value) if re.fullmatch(r"-?\d+", tok) else value


# --- host inbox ---------------------------------------------------------------

class Clock:
    """Real time; tests pass their own with the same two methods."""

    def time(self):
        return time.monotonic()

    def sleep(self, s):
        time.sleep(s)


def _stat(path):
    try:
        st = pathlib.Path(path).stat()
        return st.st_mtime_ns, st.st_size
    except FileNotFoundError:
        return None


def host_send(folder, prefix, lines, clock, timeout=10.0, consume_timeout=5.0):
    """Send terminal commands through the host inbox (protocol of
    tools/host.py); returns the new log lines, raises FleetError on no reply."""
    folder = pathlib.Path(folder)
    inbox = folder / f"{prefix}host.in"
    log = folder / f"{prefix}host.log"
    # An inbox still waiting from an earlier send means the flight loop is
    # not reading it: writing over it would lose those commands.
    end = clock.time() + consume_timeout
    while inbox.exists():
        if clock.time() >= end:
            raise FleetError(f"{inbox.name} not consumed: is the computer running?")
        clock.sleep(0.1)
    before = log.stat().st_size if log.exists() else 0
    tmp = folder / f"{prefix}host.in.tmp"
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    tmp.replace(inbox)
    end = clock.time() + timeout
    while clock.time() < end:
        size = log.stat().st_size if log.exists() else 0
        if size < before:
            before = 0  # the computer started the log afresh
        if size > before:
            with open(log, "rb") as f:
                f.seek(before)
                got = [ln for ln in f.read().decode("utf-8", "replace").splitlines() if ln.strip()]
            if len(got) >= len(lines):
                return got
        clock.sleep(0.25)
    raise FleetError(f"no reply in {log.name}: is the computer on and running the autopilot?")


def read_status(folder, prefix, clock, since=None, timeout=5.0):
    """Parsed <prefix>host.status; with `since` (an earlier _stat) waits for
    a newer one. Returns None when there is none (or no newer one)."""
    path = pathlib.Path(folder) / f"{prefix}host.status"
    end = clock.time() + timeout
    while True:
        cur = _stat(path)
        if cur is not None and (since is None or cur != since):
            try:
                value = parse_lua(path.read_text(encoding="utf-8", errors="replace"))
                if isinstance(value, dict):
                    return value
            except (OSError, LuaParseError):
                pass  # replaced while reading: try again
        if clock.time() >= end:
            return None
        clock.sleep(0.2)


def safe_state(snap):
    """(True, why) when the ship may be shut down for a deploy."""
    if not isinstance(snap, dict):
        return False, "no status"
    mode, gs = snap.get("mode"), snap.get("gs")
    slow = isinstance(gs, (int, float)) and gs < 0.5
    if snap.get("grounded") is True:
        return True, "grounded"
    if mode in ("STBY", "KILL"):
        return True, mode
    if mode == "HOVER" and slow:
        return True, "HOVER, stopped"
    if mode == "NAV" and snap.get("nav") == "ARRIVED" and slow:
        return True, "NAV ARRIVED, stopped"
    return False, "flying"


def _gs_text(gs):
    return f"{gs:.1f}" if isinstance(gs, (int, float)) else "?"


def flatten(value, prefix=""):
    """[(dotted key, value)] for printing a status snapshot."""
    if isinstance(value, dict):
        out = []
        for k in sorted(value, key=str):
            out += flatten(value[k], f"{prefix}{k}.")
        return out
    return [(prefix.rstrip("."), value)]


# --- git ----------------------------------------------------------------------

def git(repo, *args):
    r = subprocess.run(["git", *args], cwd=repo, capture_output=True)
    if r.returncode != 0:
        raise FleetError(f"git {' '.join(args)}: {r.stderr.decode('utf-8', 'replace').strip()}")
    return r.stdout


# --- archive / install --------------------------------------------------------

def archive_targets(folder):
    folder = pathlib.Path(folder)
    names = [d for d in CODE_DIRS if (folder / d).is_dir()]
    names += [f for f in ("startup.lua", "ap_ship.lua") if (folder / f).is_file()]
    names += sorted(p.name for p in folder.glob("ap*_*.dat") if p.is_file())
    return names


def archive(folder, archive_root, ship, short_sha):
    """Copy code dirs, startup.lua, ap_ship.lua and ap*_*.dat saves to
    <archive_root>/<ship>/pre-<sha>[-n]/; returns that folder."""
    base = pathlib.Path(archive_root) / ship
    dest = base / f"pre-{short_sha}"
    n = 0
    while dest.exists():
        n += 1
        dest = base / f"pre-{short_sha}-{n}"
    dest.mkdir(parents=True)
    folder = pathlib.Path(folder)
    for name in archive_targets(folder):
        src = folder / name
        if src.is_dir():
            shutil.copytree(src, dest / name)
        else:
            shutil.copy2(src, dest / name)
    return dest


def install(folder, repo, ship):
    """Replace the code dirs with HEAD's ap/ and startup.lua, write
    ap_ship.lua and ap/VERSION, then byte-compare against git. Returns
    (sha, number of files checked); raises FleetError on a mismatch."""
    folder, repo = pathlib.Path(folder), pathlib.Path(repo)
    sha = git(repo, "rev-parse", "HEAD").decode().strip()
    # Git for Windows ships core.autocrlf=true, which git archive applies;
    # the computers get the committed bytes.
    tar_bytes = git(repo, "-c", "core.autocrlf=false", "archive", "--format=tar", sha, "ap", "startup.lua")
    profile = git(repo, "show", f"{sha}:ships/{ship}.lua")
    for d in CODE_DIRS:
        if (folder / d).is_dir():
            shutil.rmtree(folder / d)
    files = []
    with tarfile.open(fileobj=io.BytesIO(tar_bytes)) as tar:
        for member in tar.getmembers():
            path = folder / member.name
            if not path.resolve().is_relative_to(folder.resolve()):
                raise FleetError(f"unsafe path in git archive: {member.name}")
            if member.isdir():
                path.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(tar.extractfile(member).read())
                files.append(member.name)
    (folder / "ap_ship.lua").write_bytes(profile)
    (folder / "ap" / "VERSION").write_bytes(sha.encode() + b"\n")
    for name in files:
        if name == "ap/VERSION":
            continue
        if (folder / name).read_bytes() != git(repo, "show", f"{sha}:{name}"):
            raise FleetError(f"{name} differs from git after install")
    if (folder / "ap_ship.lua").read_bytes() != git(repo, "show", f"{sha}:ships/{ship}.lua"):
        raise FleetError("ap_ship.lua differs from git after install")
    if (folder / "ap" / "VERSION").read_bytes() != sha.encode() + b"\n":
        raise FleetError("ap/VERSION not written")
    return sha, len(files) + 1


# --- commands -------------------------------------------------------------------

class Env:
    """Everything a command touches, so tests can point it at temp dirs and
    fakes: repo (Path), world (Path), rcon (object with command(text) or a
    callable returning one), clock (time/sleep), out (print-like)."""

    def __init__(self, repo, world, rcon, clock=None, out=print):
        self.repo, self.world = pathlib.Path(repo), pathlib.Path(world)
        self._rcon, self.clock, self.out = rcon, clock or Clock(), out

    @property
    def rcon(self):
        if callable(self._rcon) and not hasattr(self._rcon, "command"):
            self._rcon = self._rcon()
        return self._rcon

    def computer_dir(self, cid):
        return self.world / "computercraft" / "computer" / str(cid)

    @property
    def archive_root(self):
        return self.world / "computercraft" / "fleet-archive"


def cmd_list(env):
    ships = load_ships(env.repo)
    try:
        rcon = env.rcon
        if hasattr(rcon, "connect"):
            rcon.connect()
    except RconError as e:
        env.out(f"({e}: on/off shown as ?)")
        rcon = None
    for name, ship in ships.items():
        env.out(name)
        for cid in deploy_order(ship["computers"]):
            folder = env.computer_dir(cid)
            if not folder.is_dir():
                where = "no folder"
            else:
                code, _ = installed(folder)
                version = installed_version(folder)
                where = f"{code or '-'}/ {version[:7] if version else '-'}"
            state = "?"
            if rcon is not None:
                try:
                    state = power(rcon, cid) or "?"
                except RconError:
                    state = "?"
            env.out(f"  #{cid:<4} {ship['computers'][cid]:<8} {where:<16} {state}")
    return 0


def cmd_status(env, ship_name):
    ships = load_ships(env.repo)
    if ship_name not in ships:
        raise FleetError(f"no ship {ship_name} (ships/{ship_name}.lua)")
    rc = 0
    ship = ships[ship_name]
    for cid in deploy_order(ship["computers"]):
        folder = env.computer_dir(cid)
        _, prefix = installed(folder)
        env.out(f"#{cid} ({ship['computers'][cid]})")
        if prefix is None:
            env.out("  nothing installed")
            rc = 1
            continue
        before = _stat(folder / f"{prefix}host.status")
        try:
            for line in host_send(folder, prefix, ["wp list"], env.clock):
                env.out(f"  {line}")
        except FleetError as e:
            env.out(f"  {e}")
            rc = 1
            continue
        snap = read_status(folder, prefix, env.clock, since=before)
        if snap is None:
            env.out(f"  no fresh {prefix}host.status")
            rc = 1
            continue
        for key, value in flatten(snap):
            env.out(f"  {key} = {value!r}")
    return rc


def check_ship(env, ship):
    """None when every running flight computer of the ship is in a safe
    state, else the message to print. Raises FleetError on no answer."""
    for cid in deploy_order(ship["computers"]):
        if ship["computers"][cid] == "command":
            continue
        state = power(env.rcon, cid)
        if state is None:
            raise FleetError(f"#{cid}: could not read on/off from computercraft dump")
        if state != "on":
            continue
        folder = env.computer_dir(cid)
        _, prefix = installed(folder)
        if prefix is None:
            raise FleetError(f"#{cid} is on but has no autopilot installed: use --force")
        before = _stat(folder / f"{prefix}host.status")
        host_send(folder, prefix, ["wp list"], env.clock)
        snap = read_status(folder, prefix, env.clock, since=before)
        if snap is None:
            raise FleetError(f"#{cid} wrote no fresh {prefix}host.status: use --force if it is safe")
        ok, _ = safe_state(snap)
        if not ok:
            return f"{ship['name']} is flying ({snap.get('mode')}, gs {_gs_text(snap.get('gs'))}): not deployed"
    return None


def deploy_computer(env, ship, cid, short_sha):
    out, name = env.out, ship["name"]
    folder = env.computer_dir(cid)
    if not folder.is_dir():
        raise FleetError(f"#{cid}: no computer folder {folder}")
    state = power(env.rcon, cid)
    if state is None:
        raise FleetError(f"#{cid}: could not read on/off from computercraft dump")
    was_on = state == "on"
    out(f"{name} #{cid}: computer is {state}")
    crash = folder / "ap_crash.log"
    crash_before = _stat(crash)
    if was_on:
        env.rcon.command(f"computercraft shutdown #{cid}")
        end = env.clock.time() + OFF_TIMEOUT
        while power(env.rcon, cid) == "on":
            if env.clock.time() >= end:
                raise FleetError(f"#{cid} still on {OFF_TIMEOUT:g} s after shutdown")
            env.clock.sleep(0.5)
        out(f"{name} #{cid}: shut down")
    dest = archive(folder, env.archive_root, name, short_sha)
    out(f"{name} #{cid}: archived to {dest}")
    sha, count = install(folder, env.repo, name)
    out(f"{name} #{cid}: installed {sha[:7]}, {count} files match git")
    if not was_on:
        out(f"{name} #{cid}: left off (it was off)")
        return
    env.rcon.command(f"computercraft turn-on #{cid}")
    out(f"{name} #{cid}: turned on")
    start = env.clock.time()
    try:
        replies = host_send(folder, "ap_", ["wp list"], env.clock, timeout=BOOT_TIMEOUT, consume_timeout=BOOT_TIMEOUT)
    except FleetError as e:
        raise FleetError(f"#{cid} after boot: {e}")
    if not any("wp list -> OK" in r for r in replies):
        raise FleetError(f"#{cid} after boot: {' | '.join(replies)}")
    if _stat(crash) != crash_before:
        raise FleetError(f"#{cid}: /ap_crash.log appeared or changed after boot")
    out(f"{name} #{cid}: running ({env.clock.time() - start:.0f} s): {replies[-1]}")


def cmd_deploy(env, names, force=False, wait_min=None):
    if git(env.repo, "status", "--porcelain").strip():
        env.out("working tree is not clean: commit first (git status)")
        return 1
    ships = load_ships(env.repo)
    for n in names:
        if n not in ships:
            raise FleetError(f"no ship {n} (ships/{n}.lua)")
    short_sha = git(env.repo, "rev-parse", "--short", "HEAD").decode().strip()
    skipped = failed = False
    for n in sorted(names):
        ship = ships[n]
        try:
            if not force:
                deadline = env.clock.time() + (wait_min or 0) * 60
                while True:
                    msg = check_ship(env, ship)
                    if msg is None:
                        break
                    env.out(msg)
                    if wait_min is None or env.clock.time() + RECHECK > deadline:
                        break
                    env.clock.sleep(RECHECK)
                if msg is not None:
                    skipped = True
                    continue
            for cid in deploy_order(ship["computers"]):
                deploy_computer(env, ship, cid, short_sha)
            env.out(f"{n}: deployed {short_sha}")
        except FleetError as e:
            env.out(f"{n}: {e}")
            failed = True
    return 1 if failed else 2 if skipped else 0


def cmd_adopt(env, name):
    if not SHIP_NAME_RE.match(name):
        env.out(f"bad ship name '{name}'")
        return 1
    target = env.repo / "ships" / f"{name}.lua"
    if target.exists():
        env.out(f"ships/{name}.lua already exists: not adopted")
        return 1
    root = env.world / "computercraft" / "computer"
    folders = sorted((p for p in root.iterdir() if p.is_dir()), key=lambda p: (not p.name.isdigit(), int(p.name) if p.name.isdigit() else 0, p.name)) if root.is_dir() else []
    for folder in folders:
        path = folder / "ap_ship.lua"
        if not path.is_file():
            continue
        lines = path.read_bytes().decode("utf-8").splitlines(keepends=True)
        text = "".join(lines)
        m = NAME_RE.search(text)
        if not m or m.group(1) != name or not any(DRAFT_RE.match(ln.rstrip("\r\n")) for ln in lines):
            continue
        target.parent.mkdir(exist_ok=True)
        target.write_bytes("".join(ln for ln in lines if not DRAFT_RE.match(ln.rstrip("\r\n"))).encode("utf-8"))
        env.out(f"wrote ships/{name}.lua from computer {folder.name}")
        env.out(f'git add ships/{name}.lua && git commit -m "feat(ships): add {name}"')
        return 0
    env.out(f"no computer has a draft profile named {name}")
    return 1


def make_env(repo=ROOT, settings_path=SETTINGS):
    settings = load_settings(settings_path)
    world, port, password = read_server(settings["server_dir"])
    return Env(repo, world, lambda: Rcon(settings["rcon_host"], port, password))


def main(argv=None):
    parser = argparse.ArgumentParser(prog="fleet.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd")
    sub.add_parser("list", help="ships, computers, versions, on/off")
    p = sub.add_parser("status", help="send `wp list` and show the status snapshot")
    p.add_argument("ship")
    p = sub.add_parser("deploy", help="install HEAD on a ship's computers")
    p.add_argument("ship", nargs="?")
    p.add_argument("--all", action="store_true", help="every ship in ships/")
    p.add_argument("--force", action="store_true", help="skip the not-flying check")
    p.add_argument("--wait", type=float, metavar="MIN", help="re-check a flying ship every 30 s for MIN minutes")
    p = sub.add_parser("adopt", help="copy a draft profile into ships/<name>.lua")
    p.add_argument("name")
    args = parser.parse_args(argv)
    if args.cmd is None:
        parser.print_help()
        return 1
    try:
        env = make_env()
        try:
            if args.cmd == "list":
                return cmd_list(env)
            if args.cmd == "status":
                return cmd_status(env, args.ship)
            if args.cmd == "adopt":
                return cmd_adopt(env, args.name)
            if args.all == bool(args.ship):
                parser.error("deploy needs a ship name or --all")
            names = sorted(load_ships(env.repo)) if args.all else [args.ship]
            return cmd_deploy(env, names, force=args.force, wait_min=args.wait)
        finally:
            if isinstance(env._rcon, Rcon):
                env._rcon.close()
    except FleetError as e:
        print(e)
        return 1


if __name__ == "__main__":
    sys.exit(main())
