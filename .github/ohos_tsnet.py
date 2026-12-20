"""Stage the Concord pair reported by Cargo and check its pin after HAP packaging."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
from zipfile import ZipFile

CORE = "libconcord.so"
TSNET = "libconcord_tsnet.so"


def check_pin(core: bytes, library: bytes, expected: str | None = None) -> None:
    digest = hashlib.sha256(library).hexdigest()
    if not library or digest.encode("ascii") not in core:
        raise SystemExit(f"{CORE} does not pin {TSNET} SHA-256 {digest}")
    if expected is not None and digest != expected:
        raise SystemExit(f"Cargo reported {expected} for {TSNET}, got {digest}")
    print(f"Verified {TSNET} SHA-256 {digest} in {CORE}")


def stage(messages: Path, destination: Path) -> None:
    cores, runtimes = [], []
    with messages.open(encoding="utf-8") as stream:
        for line in stream:
            message = json.loads(line)
            if message["reason"] == "compiler-artifact":
                cores.extend(Path(f) for f in message["filenames"] if Path(f).name == CORE)
            elif (
                message["reason"] == "build-script-executed"
                and "#concord-tsnet@" in message["package_id"]
            ):
                env = dict(message["env"])
                if env.get("CONCORD_TSNET_LIBRARY") != TSNET:
                    raise SystemExit(f"Cargo did not build {TSNET}")
                runtime = Path(message["out_dir"]) / TSNET
                runtimes.append((runtime, env["CONCORD_TSNET_SHA256"]))
    if len(cores) != 1 or len(runtimes) != 1:
        raise SystemExit(
            f"Expected one Concord pair, got {len(cores)} cores and {len(runtimes)} runtimes"
        )
    runtime, pin = runtimes[0]
    check_pin(cores[0].read_bytes(), runtime.read_bytes(), pin)
    destination.mkdir(parents=True, exist_ok=True)
    for source in (cores[0], runtime):
        shutil.copyfile(source, destination / source.name)


def verify(hap: Path) -> None:
    with ZipFile(hap) as archive:
        paths = [f"libs/arm64-v8a/{name}" for name in (CORE, TSNET)]
        for path in paths:
            if archive.namelist().count(path) != 1:
                raise SystemExit(f"Expected exactly one {path} in {hap}")
        check_pin(archive.read(paths[0]), archive.read(paths[1]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("stage")
    build.add_argument("messages", type=Path)
    build.add_argument("destination", type=Path)
    commands.add_parser("verify").add_argument("hap", type=Path)
    args = parser.parse_args()
    if args.command == "stage":
        stage(args.messages, args.destination)
    else:
        verify(args.hap)
