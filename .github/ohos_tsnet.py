"""Stage the Concord pair reported by Cargo and check its pin after HAP packaging."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
from zipfile import ZipFile

CORE = "libconcord.so"
TSNET = "libconcord_tsnet.so"
EM_AARCH64 = 183
SHT_RELA = 4
SHT_DYNAMIC = 6
DT_NULL = 0
DT_SONAME = 14
DT_FLAGS = 30
DT_FLAGS_1 = 0x6FFFFFFB
DF_STATIC_TLS = 0x10
DF_1_GLOBAL = 0x2
R_AARCH64_TLS_TPREL = 1030
R_AARCH64_TLSDESC = 1031


def check_elf(library: bytes) -> None:
    if len(library) < 64 or library[:4] != b"\x7fELF" or library[4] != 2 or library[5] != 1:
        raise SystemExit(f"{TSNET} is not a 64-bit little-endian ELF")
    e_machine = struct.unpack_from("<H", library, 18)[0]
    if e_machine != EM_AARCH64:
        raise SystemExit(f"{TSNET} has unexpected e_machine={e_machine}, expected {EM_AARCH64}")
    e_shoff = struct.unpack_from("<Q", library, 40)[0]
    e_shentsize, e_shnum = struct.unpack_from("<HH", library, 58)
    sections = [
        struct.unpack_from("<IIQQQQIIQQ", library, e_shoff + i * e_shentsize)
        for i in range(e_shnum)
    ]

    soname = None
    dt_flags = 0
    dt_flags_1 = 0
    tls_tprel = 0
    tlsdesc = 0
    for s in sections:
        sh_type, sh_offset, sh_size, sh_link, sh_entsize = s[1], s[4], s[5], s[6], s[9]
        if sh_type == SHT_DYNAMIC:
            dynstr = sections[sh_link]
            dynstr_bytes = library[dynstr[4] : dynstr[4] + dynstr[5]]
            for pos in range(sh_offset, sh_offset + sh_size, sh_entsize or 16):
                tag, val = struct.unpack_from("<qQ", library, pos)
                if tag == DT_NULL:
                    break
                if tag == DT_SONAME:
                    end = dynstr_bytes.find(b"\x00", val)
                    soname = dynstr_bytes[val : None if end < 0 else end].decode("utf-8", "replace")
                elif tag == DT_FLAGS:
                    dt_flags = val
                elif tag == DT_FLAGS_1:
                    dt_flags_1 = val
        elif sh_type == SHT_RELA:
            for pos in range(sh_offset, sh_offset + sh_size, sh_entsize or 24):
                _, r_info, _ = struct.unpack_from("<QQq", library, pos)
                r_type = r_info & 0xFFFFFFFF
                if r_type == R_AARCH64_TLS_TPREL:
                    tls_tprel += 1
                elif r_type == R_AARCH64_TLSDESC:
                    tlsdesc += 1

    print(
        f"{TSNET} ELF: soname={soname!r} tlsdesc={tlsdesc} tls_tprel={tls_tprel} "
        f"dt_flags={dt_flags:#x} dt_flags_1={dt_flags_1:#x} global={bool(dt_flags_1 & DF_1_GLOBAL)}"
    )
    if tls_tprel != 0 or (dt_flags & DF_STATIC_TLS):
        raise SystemExit(f"{TSNET} uses static TLS (tls_tprel={tls_tprel}, dt_flags={dt_flags:#x})")
    if tlsdesc == 0:
        raise SystemExit(f"{TSNET} has no R_AARCH64_TLSDESC relocations")
    if soname != TSNET:
        raise SystemExit(f"{TSNET} DT_SONAME is {soname!r}, expected {TSNET!r}")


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
    library = runtime.read_bytes()
    check_pin(cores[0].read_bytes(), library, pin)
    check_elf(library)
    destination.mkdir(parents=True, exist_ok=True)
    for source in (cores[0], runtime):
        shutil.copyfile(source, destination / source.name)


def verify(hap: Path) -> None:
    with ZipFile(hap) as archive:
        paths = [f"libs/arm64-v8a/{name}" for name in (CORE, TSNET)]
        for path in paths:
            if archive.namelist().count(path) != 1:
                raise SystemExit(f"Expected exactly one {path} in {hap}")
        core = archive.read(paths[0])
        library = archive.read(paths[1])
        check_pin(core, library)
        check_elf(library)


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
