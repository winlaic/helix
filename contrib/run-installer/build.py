#!/usr/bin/env python3
"""Wrap trusted Helix release archives in offline Unix installers."""

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import tarfile
import tempfile


def sha256(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def repack(source, payload, name):
    # Flatten the release directory. Only copy regular files and directories,
    # never links, device nodes, ownership, xattrs or privileged mode bits.
    files = {}
    dirs = set()
    info = None
    with tarfile.open(source, "r|xz") as src, gzip.GzipFile(
        fileobj=payload, mode="wb", compresslevel=5, mtime=0, filename=""
    ) as gz, tarfile.open(fileobj=gz, mode="w|") as dest:

        def add(path, data, executable=False):
            entry = tarfile.TarInfo(path)
            entry.size = len(data)
            entry.mode = 0o755 if executable else 0o644
            dest.addfile(entry, io.BytesIO(data))
            files[path] = hashlib.sha256(data).hexdigest()

        for item in src:
            if item.name == name and item.isdir():
                continue
            root, _, path = item.name.partition("/")
            if (root != name or not re.fullmatch(r"[A-Za-z0-9_+@./-]+", path)
                    or any(p in ("", ".", "..") for p in path.split("/"))
                    or path.startswith(".helix-") or path in files):
                raise ValueError(f"Invalid release member {item.name!r}")
            if item.isdir():
                continue
            if not item.isfile():
                raise ValueError(f"Unsafe archive entry {item.name!r}")
            data = src.extractfile(item).read()
            if path == "BUILD-INFO.json":
                info = json.loads(data)
            dirs.update(parent for parent in Path(path).parents if parent != Path("."))
            add(path, data, executable=path == "hx")

        if not info or info["binary_sha256"] != files["hx"]:
            raise ValueError("Missing build metadata or incorrect hx digest")
        platform, version = info["platform"], info["version"]
        if (platform not in ("x86_64-linux", "aarch64-linux", "aarch64-macos")
                or not re.fullmatch(r"[A-Za-z0-9.+_-]+", version)
                or name != f"helix-{version}-{platform}"):
            raise ValueError("Archive name and target must match BUILD-INFO.json")
        ext = ".dylib" if platform.endswith("-macos") else ".so"
        parsers = [p for p in files if p.startswith("runtime/grammars/")]
        if not parsers or len(parsers) != info["grammar_count"] or not all(
            p.endswith(ext) for p in parsers
        ):
            raise ValueError("Wrong or missing grammar libraries")

        manifest = "".join(f"{digest}  {path}\n" for path, digest in sorted(files.items()))
        add(".helix-files", manifest.encode())
        # find counts the root, all implied directories, every file and this marker.
        count = 1 + len(dirs) + len(files) + 1
        marker = f"winlaic/helix-v1 {count} {files['.helix-files']}\n"
        add(".helix-install", marker.encode())
    return platform, version


def build(source, output):
    name = source.name.removesuffix(".tar.xz")
    template = Path(__file__).with_name("installer.sh").read_text()
    with tempfile.TemporaryFile(dir=output) as payload:
        platform, version = repack(source, payload, name)
        payload.seek(0)
        header = (template.replace("@PLATFORM@", platform).replace("@VERSION@", version)
                  .replace("@DIGEST@", sha256(payload)).rstrip() + "\n")
        header = header.replace("@START@", str(header.count("\n") + 1))
        payload.seek(0)
        target = output / (name + ".run")
        with tempfile.TemporaryDirectory(dir=output) as work:
            tmp = Path(work) / target.name
            with tmp.open("wb") as installer:
                installer.write(header.encode())
                shutil.copyfileobj(payload, installer, 1024 * 1024)
            tmp.chmod(0o755)
            os.replace(tmp, target)
        with target.open("rb") as stream:
            print(f"{sha256(stream)}  {target.name}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archives", type=Path, nargs="+")
    parser.add_argument("-o", "--output", type=Path, default=Path("target/dist"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for archive in args.archives:
        build(archive, args.output)
