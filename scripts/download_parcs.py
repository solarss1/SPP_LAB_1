#!/usr/bin/env python3
import argparse
import os
import sys
import urllib.request
import zipfile

URLS = {
    "parcs.jar": [
        "https://github.com/lionell/labs/raw/master/parcs/out/parcs.jar",
        "https://raw.githubusercontent.com/lionell/labs/master/parcs/out/parcs.jar",
        "https://github.com/lionell/labs/raw/master/parcs/parcs.jar",
        "https://raw.githubusercontent.com/lionell/labs/master/parcs/parcs.jar",
    ],
    "Daemon.jar": [
        "https://github.com/lionell/labs/raw/master/parcs/Daemon/Daemon.jar",
        "https://raw.githubusercontent.com/lionell/labs/master/parcs/Daemon/Daemon.jar",
    ],
    "TCPHostsServer.jar": [
        "https://github.com/lionell/labs/raw/master/parcs/HostsServer/TCPHostsServer.jar",
        "https://raw.githubusercontent.com/lionell/labs/master/parcs/HostsServer/TCPHostsServer.jar",
    ],
}


def is_valid_jar(path: str) -> bool:
    return os.path.isfile(path) and os.path.getsize(path) > 0 and zipfile.is_zipfile(path)


def download_one(name: str, out_dir: str) -> None:
    os.makedirs(out_dir, exist_ok=True)
    dst = os.path.join(out_dir, name)

    if is_valid_jar(dst):
        print(f"OK: {dst}")
        return

    if os.path.exists(dst):
        os.remove(dst)

    tmp = dst + ".tmp"
    if os.path.exists(tmp):
        os.remove(tmp)

    last_error = None
    for url in URLS[name]:
        print(f"Downloading {name} from {url}")
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                data = response.read()
            with open(tmp, "wb") as f:
                f.write(data)
            if is_valid_jar(tmp):
                os.replace(tmp, dst)
                print(f"Saved {dst}")
                return
            last_error = f"Downloaded file is not a valid jar: {url}"
        except Exception as exc:
            last_error = str(exc)
        finally:
            if os.path.exists(tmp):
                os.remove(tmp)

    raise RuntimeError(f"Could not download {name}. Last error: {last_error}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default=os.path.join("out", "lib"))
    parser.add_argument("items", nargs="*", default=["parcs.jar", "Daemon.jar", "TCPHostsServer.jar"])
    args = parser.parse_args()

    for item in args.items:
        if item not in URLS:
            raise SystemExit(f"Unknown item: {item}")
        download_one(item, args.out)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)
