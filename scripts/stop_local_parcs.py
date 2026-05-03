#!/usr/bin/env python3
import os
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "out" / "runtime"


def stop_pid(pid: int) -> None:
    if os.name == "nt":
        subprocess.run(["taskkill", "/PID", str(pid), "/F", "/T"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass


def main() -> int:
    stopped = False
    for name in ["daemon", "hosts-server"]:
        pid_path = RUNTIME / f"{name}.pid"
        if pid_path.exists():
            try:
                pid = int(pid_path.read_text(encoding="utf-8").strip())
                stop_pid(pid)
                print(f"Stopped {name}: pid={pid}")
                stopped = True
            except Exception as exc:
                print(f"Could not stop {name}: {exc}", file=sys.stderr)
            finally:
                try:
                    pid_path.unlink()
                except OSError:
                    pass
    if not stopped:
        print("No local PARCS pid files found.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
