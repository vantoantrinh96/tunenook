#!/usr/bin/env python3
"""Writes the licenses of the software in the app to TuneNook/Resources/Acknowledgements.txt.

Usage: scripts/make-acknowledgements.py [--check]
Run it after core/Cargo.lock, the toolchain or a Swift package changes, and after a build with
`-derivedDataPath build`, whose checkouts of the Swift packages it reads. --check writes nothing and fails if
the file is not what it would write. Needs the pinned toolchain of a Mac.
"""
import html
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

PINS = ROOT / "TuneNook.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
CHECKOUTS = ROOT / "build/SourcePackages/checkouts"
# Swift packages in the app, as the linker's file list has them. Only the first two are pinned by project.yml;
# the versions of the others may change from one build to the next, so none is named.
PINNED = {"sparkle": "Sparkle", "swift-sdk": "MCP Swift SDK"}
UNPINNED = {"eventsource": "EventSource", "swift-log": "SwiftLog", "swift-system": "Swift System"}
# Needed only by the test programs of the MCP SDK.
NOT_LINKED = {"swift-nio", "swift-atomics", "swift-collections"}

# Crates inside the Rust standard library that are in the core's archive.
STANDARD_CRATES = ["addr2line", "adler2", "cfg-if", "gimli", "hashbrown", "libc", "memchr", "miniz_oxide",
                   "object", "rustc-demangle"]

INTRO = """\
TuneNook is built with the open-source software listed here. Each part is followed by its license. The source
code of each package is at the address next to it.

The YouTube Music player and search are adapted from
{kaset}.

SQLite {sqlite} (https://sqlite.org) is in the public domain.

The IANA Time Zone Database {tzdb} (https://www.iana.org/time-zones) is in the public domain.
"""


def cargo(*arguments):
    # rustup reads rust-toolchain.toml only from inside core/.
    return subprocess.run(["cargo", *arguments], cwd=CORE, check=True, stdout=subprocess.PIPE, text=True).stdout


def linked_packages():
    """What the library is built with: no build scripts, macros, tests or other platforms."""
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


def toolchain_licenses():
    """The standard library and what is in it, as (name, text), from the notices the toolchain comes with."""
    version = find(r'channel = "([^"]+)"', CORE / "rust-toolchain.toml")
    sysroot = subprocess.run(["rustc", "--print", "sysroot"], cwd=CORE, check=True, stdout=subprocess.PIPE, text=True)
    docs = Path(sysroot.stdout.strip()) / "share/doc/rust"
    entries = [
        (f"Rust standard library {version}, with compiler-builtins (https://github.com/rust-lang/rust)",
         normalized(TEXTS / "rust-MIT.txt")),
        (f"Unicode data in the Rust standard library {version}", normalized(docs / "licenses/Unicode-3.0.txt")),
    ]
    # The first lacks some crates that the second, for the whole toolchain, has.
    pages = [(docs / name).read_text(encoding="utf-8") for name in ("COPYRIGHT-library.html", "COPYRIGHT.html")]
    for crate in STANDARD_CRATES:
        pattern = (rf"<h3>📦 {re.escape(crate)}-\d[^<]*</h3>(?:(?!<h3>).)*?"
                   r"<summary><code>LICENSE(?:-MIT)?</code></summary>\s*<pre>(.*?)</pre>")
        texts = next((found for page in pages if (found := re.findall(pattern, page, re.DOTALL))), None)
        if not texts:
            sys.exit(f"error: the toolchain has no license text for {crate}")
        # Of several versions the last, which is the newest.
        entries.append((f"{crate}, in the Rust standard library (https://crates.io/crates/{crate})",
                        cleaned(html.unescape(texts[-1]))))
    return entries


def swift_packages():
    """The Swift packages in the app, as (name, text)."""
    if not PINS.exists() or not CHECKOUTS.exists():
        sys.exit("error: no Swift packages; build the app with -derivedDataPath build first")
    pins = {pin["identity"]: pin for pin in json.loads(PINS.read_text(encoding="utf-8"))["pins"]}
    known = PINNED.keys() | UNPINNED.keys()
    if pins.keys() != known | NOT_LINKED:
        names = ", ".join(sorted(pins.keys() ^ (known | NOT_LINKED)))
        sys.exit(f"error: Swift packages added or removed: {names}; teach {Path(__file__).name} about them")
    folders = {folder.name.lower(): folder for folder in CHECKOUTS.iterdir()}
    entries = []
    for identity in sorted(known):
        pin, folder = pins[identity], folders.get(identity)
        revision = folder and subprocess.run(
            ["git", "-C", str(folder), "rev-parse", "HEAD"], check=True, stdout=subprocess.PIPE, text=True)
        if not revision or revision.stdout.strip() != pin["state"]["revision"]:
            sys.exit(f"error: {CHECKOUTS.relative_to(ROOT)} has another {identity} than Package.resolved; build again")
        name = UNPINNED.get(identity) or f"{PINNED[identity]} {pin['state']['version']}"
        files = [p for p in sorted(folder.iterdir()) if re.match(r"(?i)(licen[cs]e|notice)", p.name)]
        if not any(re.match(r"(?i)licen", p.name) for p in files):
            sys.exit(f"error: no license text in {folder}")
        entries += [(f"{name} ({pin['location'].removesuffix('.git')})", normalized(p)) for p in files]
    return entries


def find(pattern, path):
    match = re.search(pattern, path.read_text(encoding="utf-8"))
    if not match:
        sys.exit(f"error: no version in {path}")
    return match[1]


def normalized(path):
    return cleaned(path.read_text(encoding="utf-8"))


def cleaned(text):
    lines = text.replace("\r\n", "\n").split("\n")
    return "\n".join(line.rstrip() for line in lines).strip("\n")


def acknowledgements():
    packages = linked_packages()
    folders = {p["name"]: Path(p["manifest_path"]).parent for p in packages}
    users = {}  # license text: the packages under it
    entries = swift_packages() + toolchain_licenses()
    for package in packages:
        address = package["repository"] or f"https://crates.io/crates/{package['name']}"
        name = f"{package['name']} {package['version']} ({address})"
        entries += [(name, normalized(file)) for file in license_files(package)]
    for name, text in entries:
        users.setdefault(text, []).append(name)
    intro = INTRO.format(
        kaset=find(r"Adapted from (Kaset .*)\.\n", ROOT / "TuneNook/YouTubeMusic/YouTubeMusicPlayer.swift"),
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
