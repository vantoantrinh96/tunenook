#!/usr/bin/env python3
"""Writes the licenses of everything linked into the Rust core to TuneNook/Resources/Acknowledgements.txt.

Usage: scripts/make-acknowledgements.py [--check]
Run it after core/Cargo.lock or the toolchain changes. --check writes nothing and fails if the file is not
what it would write. The output is the same on every platform.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "core"
OUTPUT = ROOT / "TuneNook/Resources/Acknowledgements.txt"
TEXTS = ROOT / "scripts/licenses"
TARGET = "aarch64-apple-darwin"
RULE = "=" * 80

# Crates published without the text of their license.
WITHOUT_TEXT = {"MPL-2.0": TEXTS / "MPL-2.0.txt"}

INTRO = """\
TuneNook's core is written in Rust and contains the open-source software listed here. Each part is followed by
its license. The source code of each package is at the address next to it.

SQLite {sqlite} (https://sqlite.org) is in the public domain.

The IANA Time Zone Database {tzdb} (https://www.iana.org/time-zones) is in the public domain.
"""


def cargo(*arguments):
    # rustup reads rust-toolchain.toml only from inside core/.
    return subprocess.run(["cargo", *arguments], cwd=CORE, check=True, stdout=subprocess.PIPE, text=True).stdout


def linked_packages():
    """What ends up in the library: no build scripts, macros, tests or other platforms."""
    tree = cargo("tree", "--locked", "-p", "tunenook-ffi", "-e", "normal,no-proc-macro", "--target", TARGET,
                 "--prefix", "none", "--no-dedupe", "--format", "{p}")
    linked = {tuple(line.split()[:2]) for line in tree.splitlines() if line.strip()}
    metadata = json.loads(cargo("metadata", "--locked", "--format-version", "1", "--filter-platform", TARGET))
    packages = [p for p in metadata["packages"] if (p["name"], "v" + p["version"]) in linked and p["source"]]
    return sorted(packages, key=lambda p: (p["name"], p["version"]))


def license_files(package):
    """The files that fulfil the package's license: MIT where it may be chosen, and the Unicode one besides."""
    folder = Path(package["manifest_path"]).parent
    expression = package["license"] or ""
    files = sorted(p for p in folder.iterdir() if re.match(r"(?i)licen[cs]e", p.name))
    chosen = [p for p in files if re.match(r"(?i)licen[cs]e-mit", p.name)] if "MIT" in expression else []
    if not chosen and len(files) == 1:
        chosen = files
    if not chosen and expression in WITHOUT_TEXT:
        chosen = [WITHOUT_TEXT[expression]]
    if "AND" in expression:
        others = [p for p in files if "unicode" in p.name.lower()]
        chosen = chosen + others if others and expression.endswith("AND Unicode-3.0") else []
    if not chosen:
        sys.exit(f"error: no license text for {package['name']} ({expression}); teach {Path(__file__).name} about it")
    return chosen


def find(pattern, path):
    match = re.search(pattern, path.read_text(encoding="utf-8"))
    if not match:
        sys.exit(f"error: no version in {path}")
    return match[1]


def normalized(path):
    lines = path.read_text(encoding="utf-8").replace("\r\n", "\n").split("\n")
    return "\n".join(line.rstrip() for line in lines).strip("\n")


def acknowledgements():
    packages = linked_packages()
    folders = {p["name"]: Path(p["manifest_path"]).parent for p in packages}
    users = {}  # license text: the packages under it
    rust = find(r'channel = "([^"]+)"', CORE / "rust-toolchain.toml")
    entries = [(f"Rust standard library {rust} (https://github.com/rust-lang/rust)", [TEXTS / "rust-MIT.txt"])]
    for package in packages:
        address = package["repository"] or f"https://crates.io/crates/{package['name']}"
        entries.append((f"{package['name']} {package['version']} ({address})", license_files(package)))
    for name, files in entries:
        for file in files:
            users.setdefault(normalized(file), []).append(name)
    intro = INTRO.format(
        sqlite=find(r"\*\* version ([\d.]+\d)", folders["libsqlite3-sys"] / "sqlite3/sqlite3.c"),
        tzdb=find(r'VERSION: &str = "([^"]+)"', folders["jiff-tzdb"] / "tzname.rs"))
    parts = [intro]
    for text, names in users.items():
        parts.append("\n".join([RULE, *names, RULE, "", text, ""]))
    return "\n".join(parts)


def main():
    if sys.argv[1:] not in ([], ["--check"]):
        sys.exit("error: usage: scripts/make-acknowledgements.py [--check]")
    text = acknowledgements()
    if not sys.argv[1:]:
        OUTPUT.write_text(text, encoding="utf-8")
    elif not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != text:
        sys.exit(f"error: {OUTPUT.relative_to(ROOT)} is out of date; run scripts/make-acknowledgements.py")


if __name__ == "__main__":
    main()
