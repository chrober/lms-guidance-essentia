#!/usr/bin/env python3
"""Local-only research native build staging; no downloads, plugin install or release.

Run on the intended target OS with the exact native checkout and Rust toolchain.
Default is preflight only. --stage explicitly builds a local release binary and
copies it into a new standalone directory using the provider Bin layout.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys

PIN = "7caf1483edf8cd5933ddeb7bd7215837c6479364"
LOCK_BLOB = "9ee4a49eabee8e7297b3ede5230651c7af622471"
LOCK_SHA = "32ea6f06426878345431fc4577ef8acc7635c50d9e36b19886bd8e3553572dee"
RUST = "1.97.1"
TARGETS = {
    "aarch64-unknown-linux-gnu": ("aarch64-linux", 2, 183),
    "armv7-unknown-linux-gnueabihf": ("armhf-linux", 1, 40),
    "x86_64-unknown-linux-gnu": ("x86_64-linux", 2, 62),
    "x86_64-pc-windows-msvc": ("windows", None, 0x8664),
}
PROGRAM = "bliss-guidance-essentia"


def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def command(args, cwd, timeout=30):
    r = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       timeout=timeout, check=True)
    return r.stdout.decode("utf-8", errors="strict").strip()


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def verify_lock(source):
    require(command(["git", "rev-parse", "HEAD:Cargo.lock"], source) == LOCK_BLOB,
            "committed dependency lock blob differs")
    raw = (source/"Cargo.lock").read_bytes()
    require(hashlib.sha256(raw.replace(b"\r\n", b"\n")).hexdigest() == LOCK_SHA,
            "dependency lock differs beyond CRLF line endings")


def preflight(source):
    source = source.resolve(strict=True)
    require(source.is_dir(), "native source directory required")
    root = Path(command(["git", "rev-parse", "--show-toplevel"], source)).resolve()
    require(root == source, "select the exact native repository root")
    require(command(["git", "rev-parse", "HEAD"], source) == PIN,
            "native source revision does not match qualified pin")
    require(not command(["git", "status", "--porcelain", "--untracked-files=normal"], source),
            "native checkout contains uncommitted changes")
    verify_lock(source)
    info = command(["rustc", "+"+RUST, "-vV"], source)
    fields = dict(line.split(": ",1) for line in info.splitlines() if ": " in line)
    require(fields.get("release") == RUST, "qualified Rust toolchain required")
    target = fields.get("host")
    require(target in TARGETS, "unsupported native host target (no silent fallback)")
    return source, target


def verify_machine(path, target):
    _, cls, machine = TARGETS[target]
    with path.open("rb") as f:
        data = f.read(64)
        if cls is not None:
            require(len(data) >= 20 and data[:4] == b"\x7fELF"
                    and data[4] == cls and data[5] == 1
                    and struct.unpack_from("<H",data,18)[0] == machine,
                    "native ELF architecture mismatch")
            if target == "armv7-unknown-linux-gnueabihf":
                require(len(data) >= 40 and struct.unpack_from("<I",data,36)[0] & 0x400,
                        "ARM executable must declare hard-float ABI")
        else:
            require(len(data) == 64 and data[:2] == b"MZ", "expected Windows PE")
            offset = struct.unpack_from("<I",data,60)[0]
            require(64 <= offset <= 1024*1024, "invalid PE offset")
            f.seek(offset)
            header = f.read(6)
            require(len(header)==6 and header[:4] == b"PE\0\0"
                    and struct.unpack_from("<H",header,4)[0] == machine,
                    "Windows PE architecture mismatch")


def verify_version(binary, source):
    v = json.loads(command([str(binary),"version","--json"], source))
    require(isinstance(v,dict) and v.get("schema_version")==1
            and v.get("program")==PROGRAM and v.get("provider_id")=="essentia-guidance"
            and v.get("spi_version")==3 and v.get("version")=="0.1.0"
            and v.get("mode")=="experimental_opt_in", "native version incompatible")
    return v


def stage(source, output, target):
    # This is a new standalone staging directory, never a live LMS installation.
    output = output.absolute()
    parent = output.parent.resolve(strict=True)
    require(parent.is_dir() and not output.exists() and not output.is_symlink(),
            "choose a new staging directory under an existing parent")
    output = parent/output.name
    require(not output.is_relative_to(source) and not source.is_relative_to(output),
            "staging directory must be separate from native source checkout")
    platform, _, _ = TARGETS[target]
    name = PROGRAM + (".exe" if platform=="windows" else "")
    target_dir = source/"target"
    # Explicit native release build, no fallback to another binary or cross target.
    subprocess.run(["cargo","+"+RUST,"build","--locked","--release",
                    "--jobs","1","--target",target,"--target-dir",str(target_dir),"--bin",PROGRAM],
                   cwd=source,check=True)
    preflight(source)
    binary = (target_dir/target/"release"/name).resolve(strict=True)
    verify_machine(binary,target)
    v = verify_version(binary,source)
    expected = sha(binary)
    output.mkdir(mode=0o700)
    try:
        bin_dir = output/"Bin"/platform
        bin_dir.mkdir(parents=True)
        staged = bin_dir/name
        shutil.copy2(binary,staged)
        require(sha(staged)==expected,"staged binary checksum mismatch")
        verify_machine(staged,target)
        require(verify_version(staged,source)==v,"staged version mismatch")
        shutil.copyfile(source/"LICENSE",output/"LICENSE")
        notice = source/"third-party-licenses"/"essentia-similarity-MIT.txt"
        shutil.copyfile(notice,output/"essentia-similarity-MIT.txt")
        manifest = {
            "schema":"essentia-local-native-stage-v1","source_commit":PIN,
            "cargo_lock_sha256":LOCK_SHA,"rust_toolchain":RUST,"target":target,
            "binary":staged.relative_to(output).as_posix(),"binary_sha256":expected,
            "version":v,"locally_built":True,"production_activation":False,
            "distribution_authorized":False,
        }
        (output/"LOCAL-BUILD.json").write_text(json.dumps(manifest,indent=2)+"\n",encoding="utf-8")
    except BaseException:
        shutil.rmtree(output)
        raise
    return manifest


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--native-source",type=Path,required=True)
    p.add_argument("--output",type=Path,required=True)
    p.add_argument("--stage",action="store_true",help="explicitly build and stage; no installation")
    args=p.parse_args()
    try:
        source,target=preflight(args.native_source)
        if args.stage:
            result=stage(source,args.output,target)
        else:
            result={"status":"PREFLIGHT_PASS","source_commit":PIN,"target":target,
                    "build_started":False,"installation_changed":False}
        print(json.dumps(result,indent=2))
    except (OSError,ValueError,subprocess.SubprocessError) as exc:
        sys.exit("Local native preparation failed: "+str(exc))


if __name__=="__main__":
    main()
