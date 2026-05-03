#!/usr/bin/env python3
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out"
LIB = OUT / "lib"
RUNTIME = OUT / "runtime"
LOGS = OUT / "logs"


def start_process(name: str, jar_name: str):
    LOGS.mkdir(parents=True, exist_ok=True)
    RUNTIME.mkdir(parents=True, exist_ok=True)
    log_path = LOGS / f"{name}.log"
    pid_path = RUNTIME / f"{name}.pid"
    log = open(log_path, "ab")
    proc = subprocess.Popen(
        ["java", "-jar", str(LIB / jar_name)],
        cwd=str(RUNTIME),
        stdout=log,
        stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL,
        close_fds=os.name != "nt",
    )
    pid_path.write_text(str(proc.pid), encoding="utf-8")
    print(f"Started {name}: pid={proc.pid}, log={log_path}")


def main() -> int:
    worker_slots = int(os.environ.get("WORKERS_PER_DAEMON", os.environ.get("LOCAL_WORKER_SLOTS", "1")))
    if worker_slots < 1:
        print("WORKERS_PER_DAEMON / LOCAL_WORKER_SLOTS must be >= 1", file=sys.stderr)
        return 1

    daemon = LIB / "Daemon.jar"
    hosts = LIB / "TCPHostsServer.jar"
    if not daemon.exists() or not hosts.exists():
        print("Missing PARCS runtime jars. Run: make parcs-runtime", file=sys.stderr)
        return 1

    RUNTIME.mkdir(parents=True, exist_ok=True)
    # Repeat the same daemon IP to expose multiple logical PARCS worker slots
    # on one local machine. This matches the Azure WORKERS_PER_DAEMON behavior.
    (RUNTIME / "hosts.list").write_text("127.0.0.1\n" * worker_slots, encoding="utf-8")
    (RUNTIME / "server").write_text("127.0.0.1\n", encoding="utf-8")

    start_process("daemon", "Daemon.jar")
    time.sleep(2)
    start_process("hosts-server", "TCPHostsServer.jar")
    time.sleep(2)

    print("Local PARCS runtime is ready.")
    print(f"Registered local worker slots: {worker_slots}")
    print(f"Run: make run-parcs WORKERS={worker_slots}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
