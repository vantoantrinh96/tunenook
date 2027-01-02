#!/usr/bin/env python3
"""Writes the licenses of the software in the app to TuneNook/Resources/Acknowledgements.txt.

Usage: scripts/make-acknowledgements.py [--check]
Run it after core/Cargo.lock, the toolchain or a Swift package changes, and after a build with
`-derivedDataPath build`, whose checkouts of the Swift packages it reads. Needs the pinned toolchain of a Mac.

--check writes nothing and fails if the file is not what it would write, with one exception: of the Swift packages
project.yml does not pin, it only asks that each has a section. Package.resolved is not committed, so their next
release would otherwise fail a check of something else. Packages that are resolved but not linked do not matter:
which those are depends on the version of Xcode. A package that is new in the app is found in the linker's file list
of the last build; without that list --check says so and goes on.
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
# Swift packages in the app. Only the first two are pinned by project.yml; the versions of the others may change
# from one build to the next, so none is named.
PINNED = {"sparkle": "Sparkle", "swift-sdk": "MCP Swift SDK"}
UNPINNED = {"eventsource": "EventSource", "swift-log": "SwiftLog", "swift-system": "Swift System"}
# What those come as: the modules in the linker's file list, and the frameworks in the app.
KNOWN_PRODUCTS = {"MCP", "EventSource", "Logging", "SystemPackage", "CSystem", "Sparkle"}
BUILD = ROOT / "build/Build"
LINK_LISTS = "Intermediates.noindex/TuneNook.build/*/TuneNook.build/Objects-normal/arm64/TuneNook.LinkFileList"

# The license of https://github.com/sozercan/kaset, as its LICENSE file was on 2027-01-02.
KASET_LICENSE = TEXTS / "kaset-LICENSE.txt"
KASET = "Kaset (https://github.com/sozercan/kaset), from which the YouTube Music player and search are adapted"

# Crates inside the Rust standard library that are in the core's archive.
STANDARD_CRATES = ["addr2line", "adler2", "cfg-if", "gimli", "hashbrown", "libc", "memchr", "miniz_oxide",
                   "object", "rustc-demangle"]

INTRO = """\
TuneNook is built with the open-source software listed here. Each part is followed by its license. The source
code of each package is at the address next to it.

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


def require_known_products():
    """Fails if the last build linked a Swift package that is not listed here."""
    lists = sorted(BUILD.glob(LINK_LISTS), key=lambda path: path.stat().st_mtime)
    if not lists:
        print("warning: no linker file list in build/; not looking for new Swift packages", file=sys.stderr)
        return
    configuration = lists[-1].relative_to(BUILD / "Intermediates.noindex/TuneNook.build").parts[0]
    products = BUILD / "Products" / configuration
    # The app's own files are in a folder of their own; those of a package are next to the app.
    linked = {Path(line).stem for line in lists[-1].read_text(encoding="utf-8").splitlines()
              if Path(line).parent == products and line.endswith(".o")}
    # A test run can copy Xcode's own test frameworks into the app it hosts the tests in; they are not shipped.
    linked |= {path.stem for path in products.glob("TuneNook.app/Contents/Frameworks/*.framework")
               if path.stem != "Testing" and not path.stem.startswith(("XCT", "XCUI", "XCUnit"))}
    if unknown := sorted(linked - KNOWN_PRODUCTS):
        sys.exit(f"error: new in the app: {', '.join(unknown)}; teach {Path(__file__).name} about the package")


def swift_packages(committed):
    """The Swift packages in the app, as (name, text). Those not pinned are taken from `committed`, the sections of
    the file as it is, if given."""
    if not PINS.exists() or not CHECKOUTS.exists():
        sys.exit("error: no Swift packages; build the app with -derivedDataPath build first")
    pins = {pin["identity"]: pin for pin in json.loads(PINS.read_text(encoding="utf-8"))["pins"]}
    known = PINNED.keys() | UNPINNED.keys()
    if missing := sorted(known - pins.keys()):
        sys.exit(f"error: Swift packages removed: {', '.join(missing)}; teach {Path(__file__).name} about them")
    require_known_products()
    folders = {folder.name.lower(): folder for folder in CHECKOUTS.iterdir()}
    entries = []
    for identity in sorted(known):
        if committed is not None and identity in UNPINNED:
            sections = [(name, text) for name, text in committed if name.startswith(f"{UNPINNED[identity]} (") and text]
            if not sections:
                sys.exit(f"error: {OUTPUT.relative_to(ROOT)} has no license of {UNPINNED[identity]}; "
                         f"run scripts/{Path(__file__).name}")
            entries += sections
            continue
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


def sections(text):
    """What `acknowledgements` made `text` of, as (name, license text)."""
    parts = re.split(rf"^{RULE}\n((?:.+\n)+?){RULE}\n", text, flags=re.MULTILINE)
    return [(name, body.strip("\n")) for names, body in zip(parts[1::2], parts[2::2]) for name in names.splitlines()]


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


def acknowledgements(committed=None):
    packages = linked_packages()
    folders = {p["name"]: Path(p["manifest_path"]).parent for p in packages}
    users = {}  # license text: the packages under it
    entries = [(KASET, normalized(KASET_LICENSE))] + swift_packages(committed) + toolchain_licenses()
    for package in packages:
        address = package["repository"] or f"https://crates.io/crates/{package['name']}"
        name = f"{package['name']} {package['version']} ({address})"
        entries += [(name, normalized(file)) for file in license_files(package)]
    for name, text in entries:
        users.setdefault(text, []).append(name)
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
    if not sys.argv[1:]:
        OUTPUT.write_text(acknowledgements(), encoding="utf-8")
        return
    committed = OUTPUT.read_text(encoding="utf-8") if OUTPUT.exists() else ""
    if committed != acknowledgements(sections(committed)):
        sys.exit(f"error: {OUTPUT.relative_to(ROOT)} is out of date; run scripts/make-acknowledgements.py")


if __name__ == "__main__":
    main()
