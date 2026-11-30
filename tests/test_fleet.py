"""Offline tests for tools/fleet.py: python tests/test_fleet.py (repo root).

Temp dirs only; the RCON tests talk to a fake server on 127.0.0.1."""
import math
import pathlib
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "tools"))
import fleet  # noqa: E402


def dump_text(cid, on):
    """`computercraft dump #<id>` as RCON returns it: CC:Tweaked's table rows
    joined with no separator."""
    rows = [("Instance ID", "3"), ("Instance UUID", "0b6e1f2a-1111-2222-3333-444455556666"), ("Id", str(cid)),
            ("Label", "jazz"), ("On", "Y" if on else "N"), ("Position", "(12, 70, -40)"), ("Family", "ADVANCED")]
    return "".join(f"{k:<14}| {v}" for k, v in rows)


class FakeRcon:
    """In-process RCON double: answers dump/shutdown/turn-on from `on`."""

    def __init__(self, on):
        self.on = dict(on)
        self.sent = []

    def command(self, text):
        self.sent.append(text)
        verb, cid = text.split()[1], int(text.split("#")[1])
        if verb == "dump":
            return dump_text(cid, self.on[cid]) if cid in self.on else f"No computers matching '#{cid}'"
        if verb == "shutdown":
            self.on[cid] = False
            return "Shutdown 1/1 computers"
        if verb == "turn-on":
            self.on[cid] = True
            return "Turned on 1/1 computers"
        raise AssertionError(text)


class Computer(threading.Thread):
    """Plays a running flight loop on a computer folder: consumes the host
    inbox, appends replies to the log and writes a status snapshot. status
    may be changed while it runs; with crash set it also writes
    ap_crash.log when it answers."""

    def __init__(self, folder, prefix, status):
        super().__init__(daemon=True)
        self.folder, self.prefix, self.status = pathlib.Path(folder), prefix, status
        self.crash = False
        self.stop = threading.Event()

    def run(self):
        inbox = self.folder / f"{self.prefix}host.in"
        while not self.stop.is_set():
            if inbox.exists():
                lines = inbox.read_text(encoding="utf-8").splitlines()
                inbox.unlink()
                with open(self.folder / f"{self.prefix}host.log", "a", encoding="utf-8") as f:
                    for line in lines:
                        f.write(f"12.0 {line} -> OK no waypoints\n")
                (self.folder / f"{self.prefix}host.status").write_text(self.status, encoding="utf-8")
                if self.crash:
                    (self.folder / "ap_crash.log").write_text("startup.lua:1: boom\n", encoding="utf-8")
            time.sleep(0.05)


class StepClock:
    """Virtual time for fleet.Env: sleep(s) moves it on by s (and sleeps a
    little for real, so the Computer threads answer), then calls on_sleep(s)
    when set."""

    def __init__(self):
        self.t = 0.0
        self.on_sleep = None

    def time(self):
        return self.t

    def sleep(self, s):
        self.t += s
        time.sleep(min(s, 0.05))
        if self.on_sleep:
            self.on_sleep(s)


FLYING = """{
  t = 812.35,
  mode = "CRUISE",
  gs = 20.04,
  y = 212.5,
  tgt = {
    alt = 200,
    brg = 90,
  },
  alerts = {},
  nav = "IDLE",
  grounded = false,
  msg = "hold \\"A\\"\\
next",
}"""

HOVER_SAFE = FLYING.replace('mode = "CRUISE"', 'mode = "HOVER"').replace("gs = 20.04", "gs = 0")


def git(repo, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=repo, check=True,
                   capture_output=True)


def tree(folder):
    """{relative path: bytes} of every file under folder."""
    folder = pathlib.Path(folder)
    return {p.relative_to(folder).as_posix(): p.read_bytes() for p in sorted(folder.rglob("*")) if p.is_file()}


class Fixture(unittest.TestCase):
    """A temp git repo with ap/x.lua, startup.lua and ships/T.lua, and a
    world with computer 7 holding an old ap3/ install."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = pathlib.Path(self.tmp.name)
        self.repo = base / "repo"
        (self.repo / "ap" / "sub").mkdir(parents=True)
        (self.repo / "ships").mkdir()
        (self.repo / "ap" / "x.lua").write_bytes(b"return 1\n")
        (self.repo / "ap" / "sub" / "y.lua").write_bytes(b"return 2\n")
        (self.repo / "startup.lua").write_bytes(b"shell.run('ap')\n")
        (self.repo / "README.md").write_bytes(b"not deployed\n")
        (self.repo / "ships" / "T.lua").write_bytes(
            b'return {\n  name = "T",\n  computers = { [7] = "both" },\n  preset = "motor10",\n}\n')
        git(self.repo, "init", "-q", "-b", "master")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-q", "-m", "init")
        self.sha = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo, capture_output=True,
                                  check=True).stdout.decode().strip()
        self.world = base / "world"
        self.comp = self.world / "computercraft" / "computer" / "7"
        (self.comp / "ap3").mkdir(parents=True)
        (self.comp / "ap3" / "old.lua").write_bytes(b"old\n")
        (self.comp / "ap3" / "VERSION").write_bytes(b"a7d9885\n")
        (self.comp / "startup.lua").write_bytes(b"old startup\n")
        (self.comp / "ap3_cal.dat").write_bytes(b"{ k = 1 }")
        (self.comp / "src").mkdir()
        (self.comp / "src" / "keep.lua").write_bytes(b"1.0 leftover\n")
        self.lines = []

    def tearDown(self):
        self.tmp.cleanup()

    def env(self, rcon):
        return fleet.Env(self.repo, self.world, rcon, out=self.lines.append)


class TestParsing(unittest.TestCase):
    def test_computers(self):
        self.assertEqual(fleet.parse_computers('  computers = { [12] = "both" },'), {12: "both"})
        self.assertEqual(fleet.parse_computers('computers={[3]="flight",[4] =  "command" ,[ 5]="x"}'),
                         {3: "flight", 4: "command"})
        self.assertEqual(fleet.parse_computers('computers = {\t[3]\t=\t"flight",  [10] = "command" }'),
                         {3: "flight", 10: "command"})
        self.assertEqual(fleet.parse_computers('name = "X"\n  -- computers listed below\n'), {})

    def test_ship_name_must_match_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "A.lua"
            p.write_text('return {\n  name = "B",\n  computers = { [1] = "both" },\n}\n')
            with self.assertRaises(fleet.FleetError):
                fleet.parse_ship(p)
            p.write_text('return {\n  name = "A",\n  computers = { [1] = "both" },\n  actuators = {\n'
                         '    lift = { name = "Create_RotationSpeedController_1" },\n  },\n}\n')
            self.assertEqual(fleet.parse_ship(p)["computers"], {1: "both"})

    def test_deploy_order(self):
        self.assertEqual(fleet.deploy_order({9: "command", 4: "flight", 2: "command", 6: "both"}), [4, 6, 2, 9])

    def test_properties(self):
        props = fleet.parse_properties("#c\nlevel-name=RIBBED\nrcon.port = 25575\n\nmotd=a=b\n")
        self.assertEqual(props, {"level-name": "RIBBED", "rcon.port": "25575", "motd": "a=b"})

    def test_dump(self):
        self.assertEqual(fleet.parse_dump(dump_text(12, True)), "on")
        self.assertEqual(fleet.parse_dump(dump_text(12, False)), "off")
        self.assertEqual(fleet.parse_dump("\n".join(f"{k:<14}| {v}" for k, v in [("Id", "1"), ("On", "N")])), "off")
        self.assertEqual(fleet.parse_dump("No computers matching '#12'"), "unloaded")
        self.assertIsNone(fleet.parse_dump("Unknown or incomplete command"))

    def test_lua(self):
        v = fleet.parse_lua(FLYING)
        self.assertEqual(v["mode"], "CRUISE")
        self.assertAlmostEqual(v["gs"], 20.04)
        self.assertEqual(v["tgt"], {"alt": 200, "brg": 90})
        self.assertEqual(v["alerts"], {})
        self.assertIs(v["grounded"], False)
        self.assertEqual(v["msg"], 'hold "A"\nnext')
        v = fleet.parse_lua('{a=0/0,b=1/0,c=-1/0,d=nan,e=-nan,f=inf,g=-inf,h=1e+20,i=-3,'
                            '[ "x y" ]=true,[ 3 ]="t\\9\\065",l={"p","q",},}')
        self.assertTrue(math.isnan(v["a"]) and math.isnan(v["d"]) and math.isnan(v["e"]))
        self.assertEqual((v["b"], v["c"], v["f"], v["g"]), (math.inf, -math.inf, math.inf, -math.inf))
        self.assertEqual((v["h"], v["i"], v["x y"], v[3], v["l"]), (1e20, -3, True, "t\tA", ["p", "q"]))
        with self.assertRaises(fleet.LuaParseError):
            fleet.parse_lua('{ a = "open')


class TestSafeState(unittest.TestCase):
    def test_rules(self):
        cases = [
            ({"mode": "CRUISE", "gs": 20, "grounded": True}, True),
            ({"mode": "CRUISE", "gs": 20, "grounded": False}, False),
            ({"mode": "STBY", "gs": 30}, True),
            ({"mode": "KILL", "gs": 30}, True),
            ({"mode": "HOVER", "gs": 0.49}, True),
            ({"mode": "HOVER", "gs": 0.5}, False),
            ({"mode": "HOVER", "gs": 3}, False),
            ({"mode": "HOVER"}, False),
            ({"mode": "NAV", "nav": "ARRIVED", "gs": 0.2}, True),
            ({"mode": "NAV", "nav": "ARRIVED", "gs": 0.5}, False),
            ({"mode": "NAV", "nav": "TRANSIT", "gs": 0.2}, False),
            ({"mode": "CRUISE", "gs": 0}, False),
            (None, False),
        ]
        for snap, want in cases:
            self.assertEqual(fleet.safe_state(snap)[0], want, snap)


class FakeRconServer(threading.Thread):
    """Minimal Minecraft RCON server on 127.0.0.1 (one connection)."""

    def __init__(self, password, replies):
        super().__init__(daemon=True)
        self.password, self.replies = password, replies
        self.srv = socket.socket()
        self.srv.bind(("127.0.0.1", 0))
        self.srv.listen(1)
        self.port = self.srv.getsockname()[1]
        self.got = []

    def run(self):
        conn, _ = self.srv.accept()
        self.srv.close()
        with conn:
            authed = False
            while True:
                head = conn.recv(4)
                if len(head) < 4:
                    return
                (length,) = struct.unpack("<i", head)
                data = b""
                while len(data) < length:
                    data += conn.recv(length - len(data))
                rid, kind = struct.unpack("<ii", data[:8])
                assert data[-2:] == b"\x00\x00"
                body = data[8:-2].decode()
                self.got.append((kind, body))

                def reply(i, k, text):
                    raw = text.encode()
                    conn.sendall(struct.pack("<iii", len(raw) + 10, i, k) + raw + b"\x00\x00")
                if kind == 3:
                    authed = body == self.password
                    reply(rid if authed else -1, 2, "")
                    if not authed:
                        return
                elif kind == 2 and authed:
                    text = self.replies.get(body, f"Unknown command {body}")
                    # Vanilla splits a reply into 4096-character packets.
                    chunks = [text[i:i + 4096] for i in range(0, len(text), 4096)] or [""]
                    for c in chunks:
                        reply(rid, 0, c)


class TestRcon(unittest.TestCase):
    def test_good_password(self):
        long = "x" * 5000
        srv = FakeRconServer("s3cret", {"computercraft dump #12": dump_text(12, True), "long": long})
        srv.start()
        with fleet.Rcon("127.0.0.1", srv.port, "s3cret", timeout=2) as r:
            self.assertEqual(fleet.power(r, 12), "on")
            self.assertEqual(r.command("long"), long)
        srv.join(2)
        self.assertEqual(srv.got[0], (3, "s3cret"))
        self.assertEqual(srv.got[1], (2, "computercraft dump #12"))

    def test_bad_password(self):
        srv = FakeRconServer("s3cret", {})
        srv.start()
        r = fleet.Rcon("127.0.0.1", srv.port, "hunter2-guess", timeout=2)
        with self.assertRaises(fleet.RconError) as cm:
            r.command("computercraft dump #12")
        self.assertIn("authentication failed", str(cm.exception))
        self.assertNotIn("hunter2", str(cm.exception))
        r.close()


class TestInstall(Fixture):
    def test_archive_install_compare(self):
        dest = fleet.archive(self.comp, self.world / "computercraft" / "fleet-archive", "T", self.sha[:7])
        self.assertEqual(dest.name, f"pre-{self.sha[:7]}")
        self.assertEqual((dest / "ap3" / "old.lua").read_bytes(), b"old\n")
        self.assertEqual((dest / "ap3_cal.dat").read_bytes(), b"{ k = 1 }")
        self.assertEqual((dest / "startup.lua").read_bytes(), b"old startup\n")
        self.assertFalse((dest / "src").exists())
        again = fleet.archive(self.comp, self.world / "computercraft" / "fleet-archive", "T", self.sha[:7])
        self.assertEqual(again.name, f"pre-{self.sha[:7]}-1")

        sha, count = fleet.install(self.comp, self.repo, "T")
        self.assertEqual((sha, count), (self.sha, 4))
        self.assertFalse((self.comp / "ap3").exists())
        self.assertEqual((self.comp / "ap3_cal.dat").read_bytes(), b"{ k = 1 }")
        self.assertEqual((self.comp / "src" / "keep.lua").read_bytes(), b"1.0 leftover\n")
        self.assertFalse((self.comp / "README.md").exists())
        for rel, src in [("ap/x.lua", "ap/x.lua"), ("ap/sub/y.lua", "ap/sub/y.lua"),
                         ("startup.lua", "startup.lua"), ("ap_ship.lua", "ships/T.lua")]:
            self.assertEqual((self.comp / rel).read_bytes(), (self.repo / src).read_bytes(), rel)
        self.assertEqual((self.comp / "ap" / "VERSION").read_bytes(), self.sha.encode() + b"\n")
        self.assertEqual(fleet.installed(self.comp), ("ap", "ap_"))
        self.assertEqual(fleet.installed_version(self.comp), self.sha)

    def test_deploy_computer_off(self):
        rcon = FakeRcon({7: False})
        rc = fleet.cmd_deploy(self.env(rcon), ["T"])
        self.assertEqual(rc, 0, self.lines)
        self.assertEqual((self.comp / "ap" / "x.lua").read_bytes(), b"return 1\n")
        self.assertTrue((self.world / "computercraft" / "fleet-archive" / "T" / f"pre-{self.sha[:7]}" / "ap3").is_dir())
        self.assertNotIn("computercraft turn-on #7", rcon.sent)
        self.assertNotIn("computercraft shutdown #7", rcon.sent)

    def test_deploy_dirty_tree(self):
        (self.repo / "ap" / "x.lua").write_bytes(b"return 3\n")
        self.assertEqual(fleet.cmd_deploy(self.env(FakeRcon({7: False})), ["T"]), 1)
        self.assertTrue((self.comp / "ap3").is_dir())

    def test_deploy_refused_when_flying(self):
        # The computer runs an older install (ap3/), so the inbox is ap3_host.*.
        rcon = FakeRcon({7: True})
        before = tree(self.comp)
        pc = Computer(self.comp, "ap3_", FLYING)
        pc.start()
        try:
            rc = fleet.cmd_deploy(self.env(rcon), ["T"])
        finally:
            pc.stop.set()
            pc.join(2)
        self.assertEqual(rc, 2)
        self.assertIn("T is flying (CRUISE, gs 20.0): not deployed", self.lines)
        after = tree(self.comp)
        for name in ("ap3_host.log", "ap3_host.status"):
            after.pop(name, None)
        self.assertEqual(after, before)
        self.assertFalse((self.world / "computercraft" / "fleet-archive").exists())
        self.assertEqual(rcon.sent, ["computercraft dump #7"])
        self.assertIn("wp list -> OK", (self.comp / "ap3_host.log").read_text())

    def deploy_running(self, ap3_status, ap_computer=True, crash=False, wait_min=None, on_sleep=None):
        """Deploy T to computer 7, on and running an ap3/ install that
        answers with ap3_status; with ap_computer the new install answers
        after boot too. Returns rc, rcon."""
        rcon = FakeRcon({7: True})
        clock = StepClock()
        old = Computer(self.comp, "ap3_", ap3_status)
        pcs = [old]
        if ap_computer:
            new = Computer(self.comp, "ap_", HOVER_SAFE)
            new.crash = crash
            pcs.append(new)
        if on_sleep:
            clock.on_sleep = lambda s: on_sleep(old, s)
        for pc in pcs:
            pc.start()
        try:
            env = fleet.Env(self.repo, self.world, rcon, clock=clock, out=self.lines.append)
            rc = fleet.cmd_deploy(env, ["T"], wait_min=wait_min)
        finally:
            for pc in pcs:
                pc.stop.set()
            for pc in pcs:
                pc.join(2)
        return rc, rcon

    def test_deploy_running_computer(self):
        rc, rcon = self.deploy_running(HOVER_SAFE)
        self.assertEqual(rc, 0, self.lines)
        self.assertIn("computercraft shutdown #7", rcon.sent)
        self.assertIn("computercraft turn-on #7", rcon.sent)
        self.assertTrue(any(line.startswith("T #7: running") for line in self.lines), self.lines)

    def test_deploy_crash_after_boot(self):
        rc, _ = self.deploy_running(HOVER_SAFE, crash=True)
        self.assertEqual(rc, 1, self.lines)
        self.assertIn("T: #7: /ap_crash.log appeared or changed after boot", self.lines)

    def test_deploy_no_reply_after_boot(self):
        rc, _ = self.deploy_running(HOVER_SAFE, ap_computer=False)
        self.assertEqual(rc, 1, self.lines)
        self.assertTrue(any(line.startswith("T: #7 after boot:") for line in self.lines), self.lines)

    def test_deploy_wait(self):
        def land(pc, s):
            if s >= fleet.RECHECK:
                pc.status = HOVER_SAFE

        rc, _ = self.deploy_running(FLYING, wait_min=1, on_sleep=land)
        self.assertEqual(rc, 0, self.lines)
        flying = "T is flying (CRUISE, gs 20.0): not deployed"
        self.assertEqual(self.lines.count(flying), 1, self.lines)
        done = [i for i, line in enumerate(self.lines) if line.startswith("T: deployed")]
        self.assertTrue(done and self.lines.index(flying) < done[0], self.lines)


class TestAdopt(Fixture):
    def test_adopt(self):
        draft = self.world / "computercraft" / "computer" / "21"
        draft.mkdir(parents=True)
        (draft / "ap_ship.lua").write_bytes(
            b'return {\n  name = "New-One",\n  draft = true,\n  computers = { [21] = "both" },\n}\n')
        self.assertEqual(fleet.cmd_adopt(self.env(None), "New-One"), 0)
        self.assertEqual((self.repo / "ships" / "New-One.lua").read_bytes(),
                         b'return {\n  name = "New-One",\n  computers = { [21] = "both" },\n}\n')
        self.assertIn('git add ships/New-One.lua && git commit -m "feat(ships): add New-One"', self.lines)
        # Now it exists: a second adopt is refused and leaves the file alone.
        (self.repo / "ships" / "New-One.lua").write_bytes(b"mine")
        self.assertEqual(fleet.cmd_adopt(self.env(None), "New-One"), 1)
        self.assertEqual((self.repo / "ships" / "New-One.lua").read_bytes(), b"mine")

    def test_adopt_needs_draft(self):
        (self.comp / "ap_ship.lua").write_bytes(b'return {\n  name = "Old",\n  computers = { [7] = "both" },\n}\n')
        self.assertEqual(fleet.cmd_adopt(self.env(None), "Old"), 1)
        self.assertEqual(fleet.cmd_adopt(self.env(None), "Missing"), 1)
        self.assertFalse((self.repo / "ships" / "Old.lua").exists())


if __name__ == "__main__":
    unittest.main(verbosity=1)
