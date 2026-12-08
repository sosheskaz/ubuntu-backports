#!/usr/bin/env python3
"""Steps of scripts/rust-vendor.sh that parse Cargo, Debian or SPDX data.

Usage: rust_vendor.py COMMAND ARGS...  (run with python3 -I)

  lock-subset UPSTREAM_LOCK VENDORED_LOCK
      Fail unless every package in VENDORED_LOCK is in UPSTREAM_LOCK with the
      same version, source and checksum. Vendoring may only drop packages.
  dh-clean-hazards VENDOR_DIR
      Fail if a vendored file has a name dh_clean deletes (the build would
      then fail cargo's checksum verification).
  msrv VENDOR_DIR ROOT_CARGO_TOML
      Print "<version> <crate>@<version>" for the highest rust-version
      declared by the root crate or a vendored crate with code.
  rewrite-control CONTROL TOOLCHAIN VENDORED_SOURCES
      Replace the archive crate build dependencies with vendored ones.
  rewrite-rules RULES TOOLCHAIN
      Point dh-cargo at rust-vendor/ and the chosen toolchain.

TOOLCHAIN is an Ubuntu versioned toolchain such as 1.97, or empty for the
series' default rustc.
"""
import fnmatch
import re
import sys
import tomllib
from pathlib import Path

VENDOR_DIR = "rust-vendor"


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


# --- Cargo.lock ----------------------------------------------------------------


def lock_packages(path):
    with open(path, "rb") as f:
        lock = tomllib.load(f)
    return {
        (p["name"], p["version"], p.get("source", "")): p.get("checksum", "")
        for p in lock.get("package", [])
    }


def lock_subset(upstream_path, vendored_path):
    upstream = lock_packages(upstream_path)
    vendored = lock_packages(vendored_path)
    added = sorted(f"{n}@{v}" for (n, v, _) in vendored.keys() - upstream.keys())
    changed = sorted(f"{n}@{v}" for (n, v, s) in vendored.keys() & upstream.keys() if vendored[(n, v, s)] != upstream[(n, v, s)])
    dropped = sorted(f"{n}@{v}" for (n, v, _) in upstream.keys() - vendored.keys())
    if dropped:
        print(f"not needed after Debian's patches: {', '.join(dropped)}", file=sys.stderr)
    if added or changed:
        die(
            "vendoring resolved crates that upstream's Cargo.lock does not pin "
            f"(added: {', '.join(added) or 'none'}; checksum changed: {', '.join(changed) or 'none'}). "
            "Debian's patches probably change dependency requirements; vendored "
            "mode ships only upstream's locked crates, so this needs a decision."
        )


# --- Vendored crates -----------------------------------------------------------


def has_code(crate_dir):
    """Mirror dh-cargo-vendored-sources: cargo-vendor-filterer replaces crates
    for other platforms with stubs whose only source is an empty src/lib.rs."""
    if (crate_dir / "lib.rs").is_file() and (crate_dir / "lib.rs").stat().st_size:
        return True
    src = crate_dir / "src"
    if src.is_dir():
        return any(f.is_file() and f.stat().st_size for f in src.iterdir())
    # A crate with a custom entry point: count it, as dh-cargo does.
    return True


def vendored_crates(vendor_dir):
    """Yield (name, version, manifest) for each vendored crate with code."""
    for crate_dir in sorted(Path(vendor_dir).iterdir()):
        manifest_path = crate_dir / "Cargo.toml"
        if not crate_dir.is_dir() or not manifest_path.is_file() or not has_code(crate_dir):
            continue
        with open(manifest_path, "rb") as f:
            manifest = tomllib.load(f)
        package = manifest.get("package", {})
        yield package.get("name", crate_dir.name), str(package.get("version", "?")), manifest


# The default patterns of dh_clean(1), which runs before every package build.
DH_CLEAN_FILES = ["#*#", "*~", ".*~", "DEADJOE", "*.orig", "*.rej", "*.bak", ".*.orig", ".*.rej", ".SUMS", "TAGS"]
DH_CLEAN_DIRS = ["autom4te.cache", "__pycache__"]


def dh_clean_hazards(vendor_dir):
    root = Path(vendor_dir)
    hits = []
    for path in sorted(root.rglob("*")):
        name = path.name
        if path.is_dir():
            if name in DH_CLEAN_DIRS:
                hits.append(path)
        elif any(fnmatch.fnmatchcase(name, p) for p in DH_CLEAN_FILES) or (
            path.parent.name == ".deps" and name.endswith(".P")
        ):
            hits.append(path)
    if hits:
        die(
            "dh_clean would delete these vendored files, and cargo would then reject "
            "the crates' checksums: " + ", ".join(str(h.relative_to(root)) for h in hits)
        )


def version_key(v):
    return tuple(int(x) for x in re.findall(r"\d+", v)[:3])


def msrv(vendor_dir, root_manifest_path):
    with open(root_manifest_path, "rb") as f:
        root = tomllib.load(f).get("package", {})
    best = (str(root.get("rust-version", "0")), f"{root.get('name', '?')}@{root.get('version', '?')}")
    for name, version, manifest in vendored_crates(vendor_dir):
        rv = manifest.get("package", {}).get("rust-version")
        if isinstance(rv, str) and version_key(rv) > version_key(best[0]):
            best = (rv, f"{name}@{version}")
    print(f"{best[0]} {best[1]}")


# --- debian/control and debian/rules -------------------------------------------


def split_relations(value):
    return [r.strip() for r in value.replace("\n", " ").split(",") if r.strip()]


def relation_names(relation):
    """Package names in one relation, which may be an alternative (a | b)."""
    return [re.split(r"[\s(:\[<]", alt.strip(), maxsplit=1)[0] for alt in relation.split("|")]


def format_relations(relations):
    """wrap-and-sort layout: an empty first line, then one relation per line."""
    return "".join(f"\n {r}," for r in relations).rstrip(",")


def rewrite_control(control_path, toolchain, vendored_sources):
    """Edit the source paragraph only; binary paragraphs stay as Debian wrote them."""
    text = Path(control_path).read_text(encoding="utf-8")
    source, sep, rest = text.partition("\n\n")
    if not source.startswith("Source:"):
        die(f"{control_path}: the first paragraph is not the source paragraph")

    # Fields as (name, raw value) in order; continuation lines stay in the value.
    fields = []
    for line in source.split("\n"):
        if line.startswith((" ", "\t")) and fields:
            fields[-1][1] += "\n" + line
        elif line.startswith("#"):
            fields.append([line, None])  # a comment, kept verbatim
        elif ":" in line:
            name, value = line.split(":", 1)
            fields.append([name, value])
        elif line.strip():
            die(f"{control_path}: cannot parse source paragraph line: {line}")
    names = [f[0].lower() for f in fields if f[1] is not None]
    if "xs-vendored-sources-rust" in names:
        die(f"{control_path}: already has XS-Vendored-Sources-Rust; not a Debian archive-crate package")

    arch_field = "build-depends-arch" if "build-depends-arch" in names else "build-depends"
    removed = []
    for field in fields:
        if field[1] is None:
            continue
        lname = field[0].lower()
        if lname not in ("build-depends", "build-depends-arch"):
            continue
        kept = []
        for rel in split_relations(field[1]):
            if any(n.startswith("librust-") for n in relation_names(rel)):
                removed.append(rel)
            else:
                kept.append(rel)
        if lname == "build-depends" and "cargo-auditable" not in [n for r in kept for n in relation_names(r)]:
            # Ubuntu's cargo wrapper embeds the crate list in each binary.
            kept.append("cargo-auditable")
        if lname == arch_field and toolchain:
            kept += [f"rustc-{toolchain}:native", f"cargo-{toolchain}:native"]
        field[1] = format_relations(kept)
    if not removed:
        die(f"{control_path}: no librust-*-dev build dependencies found; is this a debcargo package?")
    fields.append(["XS-Vendored-Sources-Rust", " " + vendored_sources])

    out = "\n".join(f[0] if f[1] is None else f"{f[0]}:{f[1]}" for f in fields)
    Path(control_path).write_text(out + sep + rest, encoding="utf-8")
    print(f"dropped {len(removed)} archive crate build dependencies", file=sys.stderr)


RULES_MARKER = "# ubuntu-backports: vendored Rust build"


def rewrite_rules(rules_path, toolchain):
    text = Path(rules_path).read_text(encoding="utf-8")
    if not re.search(r"--buildsystem[= ]cargo\b", text):
        die(f"{rules_path}: does not use dh's cargo buildsystem; vendored mode supports only that")
    if "CARGO_VENDOR_DIR" in text or RULES_MARKER in text:
        die(f"{rules_path}: already configures vendoring")
    lines = [
        RULES_MARKER,
        f"# Crates come from {VENDOR_DIR}/ (the orig-{VENDOR_DIR} tarball, vendored",
        "# from upstream's Cargo.lock), not from the archive's librust-*-dev packages.",
        f"export CARGO_VENDOR_DIR = {VENDOR_DIR}",
        "export CARGO_NET_OFFLINE = true",
        "export UBUNTU_ENABLE_CARGO_AUDITABLE = 1",
    ]
    if toolchain:
        lines += [
            # dh-cargo always runs /usr/share/cargo/bin/cargo, the wrapper of
            # the default cargo; that cargo then runs the rustc found on PATH.
            f"# Compile with rustc-{toolchain}: dh-cargo's cargo runs the first rustc on PATH.",
            f"export PATH := /usr/lib/rust-{toolchain}/bin:$(PATH)",
        ]
    head, nl, body = text.partition("\n")
    if not head.startswith("#!"):
        die(f"{rules_path}: expected a #! line")
    Path(rules_path).write_text(head + nl + "\n".join(lines) + "\n" + body, encoding="utf-8")


# --- CLI -------------------------------------------------------------------------


COMMANDS = {
    "lock-subset": (lock_subset, 2),
    "dh-clean-hazards": (dh_clean_hazards, 1),
    "msrv": (msrv, 2),
    "rewrite-control": (rewrite_control, 3),
    "rewrite-rules": (rewrite_rules, 2),
}


def main(argv):
    if len(argv) < 2 or argv[1] not in COMMANDS or len(argv) - 2 != COMMANDS[argv[1]][1]:
        die("usage: rust_vendor.py " + "|".join(COMMANDS) + " ARGS... (see the module docstring)")
    COMMANDS[argv[1]][0](*argv[2:])


if __name__ == "__main__":
    main(sys.argv)
