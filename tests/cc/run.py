"""Run the CraftOS-PC smoke scenarios.

Usage: python tests/cc/run.py <path to CraftOS-PC_console.exe> [--ship motor|rsc] [scenario ...]

Each hardware family has its own harness, hull model and test ship:
  motor  tests/cc/harness_motor.lua, tests/world_motor.lua, tests/ships/bomber.lua
         scenarios both, missing, velocity, nav, fault, weapons, setup
  rsc    tests/cc/harness_rsc.lua, tests/world_rsc.lua, tests/ships/rsc.lua
         scenarios both, missing, flight, nav, fault
Without --ship every scenario of both families runs (motor first). Each
scenario stages the repo into a throwaway CraftOS data directory (the
harness as startup.lua, the hull model as /tests/world.lua, the ship as
/ap_ship.lua), runs the emulator headless as computer 5, and prints
/report.txt. Scenario setup runs tests/cc/harness_setup.lua instead, with
no ship staged: the setup wizard writes the draft /ap_ship.lua.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]

FAMILIES = {
    "motor": {"ship": "bomber", "scenarios": ["both", "missing", "velocity", "nav", "fault", "weapons", "setup"]},
    "rsc": {"ship": "rsc", "scenarios": ["both", "missing", "flight", "nav", "fault"]},
}


def run(exe: str, family: str, scenario: str) -> bool:
    data = pathlib.Path(tempfile.mkdtemp(prefix=f"apcc-{family}-{scenario}-"))
    # The harness runs as computer 5.
    comp = data / "computer" / "5"
    shutil.copytree(ROOT / "ap", comp / "ap")
    (comp / "tests").mkdir(parents=True)
    shutil.copy(ROOT / "tests" / f"world_{family}.lua", comp / "tests" / "world.lua")
    shutil.copy(ROOT / "startup.lua", comp / "ap_start.lua")
    harness = "harness_setup.lua" if scenario == "setup" else f"harness_{family}.lua"
    if scenario != "setup":
        shutil.copy(ROOT / "tests" / "ships" / f"{FAMILIES[family]['ship']}.lua", comp / "ap_ship.lua")
    shutil.copy(ROOT / "tests" / "cc" / harness, comp / "startup.lua")
    (comp / "scenario.txt").write_text(scenario)
    try:
        proc = subprocess.run(
            [exe, "--headless", "--directory", str(data), "--id", "5"],
            capture_output=True, text=True, timeout=700,
            cwd=str(pathlib.Path(exe).parent),
        )
        out = proc.stdout
    except subprocess.TimeoutExpired as exc:
        out = (exc.stdout or b"").decode(errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        print(f"[{family} {scenario}] emulator timed out")
    report = comp / "report.txt"
    print(f"===== {family} scenario {scenario} =====")
    if report.exists():
        text = report.read_text()
        print(text)
        ok = text.rstrip().endswith("ALL CC CHECKS PASSED")
    else:
        print("no report written; emulator output tail:")
        print(out[-3000:])
        crash = comp / "ap_crash.log"
        if crash.exists():
            print("ap_crash.log: " + crash.read_text())
        ok = False
    shutil.rmtree(data, ignore_errors=True)
    return ok


def main() -> int:
    args = sys.argv[1:]
    exe = args.pop(0)
    families = list(FAMILIES)
    if args and args[0] == "--ship":
        families = [args[1]]
        args = args[2:]
    results = []
    for family in families:
        for scenario in args or FAMILIES[family]["scenarios"]:
            results.append(run(exe, family, scenario))
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
