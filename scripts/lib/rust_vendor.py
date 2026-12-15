#!/usr/bin/env python3
"""Steps of scripts/rust-vendor.sh that parse Cargo, Debian or SPDX data.

Usage: rust_vendor.py COMMAND ARGS...  (run with python3 -I)

  lock-subset UPSTREAM_LOCK VENDORED_LOCK
      Fail unless every package in VENDORED_LOCK is in UPSTREAM_LOCK with the
      same version, source and checksum. Vendoring may only drop packages.
  licenses VENDOR_DIR
      Fail unless every vendored crate with code can be used under licences
      from LICENSE_ALLOWLIST alone, per its Cargo.toml license expression.
  copyright-inventory VENDOR_DIR
      Print the crate identities and file digests for a notice review.
  add-copyright VENDOR_DIR INVENTORY NOTICES COPYRIGHT
      Verify the reviewed inventory and append the DEP-5 notice stanzas.
  msrv VENDOR_DIR ROOT_CARGO_TOML
      Print "<version> <crate>@<version>" for the highest rust-version
      declared by the root crate or a vendored crate with code.
  rewrite-control CONTROL TOOLCHAIN VENDORED_SOURCES [BUILD_DEPENDS]
      Replace the archive crate build dependencies with vendored ones, and
      add BUILD_DEPENDS (space-separated package names): the system
      libraries that vendored -sys crates link.
  rewrite-own-control CONTROL TOOLCHAIN VENDORED_SOURCES [BUILD_DEPENDS]
      The same for this repository's own packaging (SOURCE=crates-io), which
      names no archive crates.
  rewrite-control-trixie CONTROL VENDOR_DIR MSRV
      Use vendored crates and the Trixie backports toolchain.
  rewrite-rules RULES TOOLCHAIN
      Point dh-cargo at rust-vendor/ and the chosen toolchain, and include
      debian/rust-std-license.mk, which ships the Rust standard library's notices.
  add-std-license RULES
      Include debian/rust-std-license.mk in rules written for a vendored build
      (a Trixie rules file).

TOOLCHAIN is an Ubuntu versioned toolchain such as 1.97, or empty for the
series' default rustc.
"""

import hashlib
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
    changed = sorted(
        f"{n}@{v}"
        for (n, v, s) in vendored.keys() & upstream.keys()
        if vendored[(n, v, s)] != upstream[(n, v, s)]
    )
    dropped = sorted(f"{n}@{v}" for (n, v, _) in upstream.keys() - vendored.keys())
    if dropped:
        print(
            f"not needed after Debian's patches: {', '.join(dropped)}", file=sys.stderr
        )
    if added or changed:
        die(
            "vendoring resolved crates that upstream's Cargo.lock does not pin "
            f"(added: {', '.join(added) or 'none'}; checksum changed: {', '.join(changed) or 'none'}). "
            "Debian's patches probably change dependency requirements; vendored "
            "mode ships only upstream's locked crates, so this needs a decision."
        )


# --- Vendored crates -----------------------------------------------------------


def has_code(crate_dir):
    """cargo-vendor-filterer replaces other platforms' crates with stubs whose
    only source is an empty src/lib.rs. Any non-empty .rs file, wherever the
    crate keeps its sources, means code: a misjudged crate would silently skip
    the licence and MSRV checks, so err towards checking it."""
    return any(f.is_file() and f.stat().st_size for f in Path(crate_dir).rglob("*.rs"))


def vendored_crates(vendor_dir):
    """Yield (directory, name, version, manifest) for crates with code."""
    for crate_dir in sorted(Path(vendor_dir).iterdir()):
        manifest_path = crate_dir / "Cargo.toml"
        if (
            not crate_dir.is_dir()
            or not manifest_path.is_file()
            or not has_code(crate_dir)
        ):
            continue
        with open(manifest_path, "rb") as f:
            manifest = tomllib.load(f)
        package = manifest.get("package", {})
        yield (
            crate_dir,
            package.get("name", crate_dir.name),
            str(package.get("version", "?")),
            manifest,
        )


# Licences (SPDX identifiers) a vendored crate may be used under. The
# permissive ones ask nothing of the PPA beyond keeping notices, which the
# source package does. MPL-2.0 is copyleft for the covered files only, and
# the source package carries them. Anything else, LGPL included, is a
# decision for a human, not this check.
LICENSE_ALLOWLIST = {
    "0BSD",
    "Apache-2.0",
    "Apache-2.0 WITH LLVM-exception",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "BSL-1.0",
    "CC0-1.0",
    "ISC",
    "MIT",
    "MIT-0",
    "MPL-2.0",
    "Unicode-3.0",
    "Unicode-DFS-2016",
    "Unlicense",
    "Zlib",
}
_ALLOWED = {lic.casefold() for lic in LICENSE_ALLOWLIST}


def license_allowed(expression):
    """Whether an SPDX license expression can be satisfied with allowlisted
    licences alone: OR needs one side, AND both. crates.io still has the
    legacy "MIT/Apache-2.0" form, which means OR. Raises ValueError on syntax
    it cannot read."""
    tokens = re.findall(r"[()]|[^\s()]+", expression.replace("/", " OR "))
    pos = 0

    def peek():
        return tokens[pos].upper() if pos < len(tokens) else None

    def take(what=None):
        """Consume one token; with `what`, it must be an identifier."""
        nonlocal pos
        if what and (peek() is None or peek() in ("AND", "OR", "WITH", "(", ")")):
            raise ValueError(f"expected {what} at token {pos + 1}")
        pos += 1
        return tokens[pos - 1]

    # Every operand is parsed, even once the result is known, so that bad
    # syntax anywhere is reported rather than short-circuited past.
    def disjunction():
        ok = conjunction()
        while peek() == "OR":
            take()
            ok = conjunction() or ok
        return ok

    def conjunction():
        ok = term()
        while peek() == "AND":
            take()
            ok = term() and ok
        return ok

    def term():
        if peek() == "(":
            take()
            ok = disjunction()
            if peek() != ")":
                raise ValueError("unbalanced parenthesis")
            take()
            return ok
        lic = take("a licence")
        if peek() == "WITH":
            take()
            lic = f"{lic} WITH {take('an exception')}"
        return lic.casefold() in _ALLOWED

    ok = disjunction()
    if pos != len(tokens):
        raise ValueError(f"unexpected {tokens[pos]!r}")
    return ok


def licenses(vendor_dir):
    problems = []
    count = 0
    for _, name, version, manifest in vendored_crates(vendor_dir):
        count += 1
        package = manifest.get("package", {})
        expression = package.get("license")
        if not isinstance(expression, str) or not expression.strip():
            hint = (
                f" (license-file: {package['license-file']})"
                if "license-file" in package
                else ""
            )
            problems.append(f"{name}@{version}: no SPDX license expression{hint}")
            continue
        try:
            if not license_allowed(expression):
                problems.append(f"{name}@{version}: {expression}")
        except ValueError as e:
            problems.append(f"{name}@{version}: cannot read {expression!r}: {e}")
    if problems:
        die(
            "these vendored crates are not available under the allowlisted licences "
            "(LICENSE_ALLOWLIST in scripts/lib/rust_vendor.py):\n  "
            + "\n  ".join(problems)
        )
    print(
        f"all {count} vendored crates with code are under allowlisted licences",
        file=sys.stderr,
    )


def copyright_inventory(vendor_dir):
    inventory = {}
    crate_paths = set()
    for directory, name, version, _ in vendored_crates(vendor_dir):
        digest = hashlib.sha256(directory.name.encode() + b"\0")
        for path in sorted(directory.rglob("*")):
            if path.is_symlink():
                die(f"{name}@{version}: symlink in the audited crate: {path}")
            if path.is_file() and path != directory / ".cargo-checksum.json":
                # Cargo's generated checksum file can vary with its serializer.
                # Include actual file contents so changes to embedded headers,
                # notice files, or Cargo metadata all require a fresh review.
                digest.update(path.relative_to(directory).as_posix().encode() + b"\0")
                with path.open("rb") as source:
                    digest.update(hashlib.file_digest(source, "sha256").digest())
        identity = f"{name}@{version}"
        if identity in inventory:
            die(f"duplicate vendored crate {identity}")
        inventory[identity] = digest.hexdigest()
        crate_paths.add(f"rust-vendor/{directory.name}/*")
    return inventory, crate_paths


def print_copyright_inventory(vendor_dir):
    inventory, _ = copyright_inventory(vendor_dir)
    for identity, digest in sorted(inventory.items()):
        print(f"{identity}\t{digest}")


def add_copyright(vendor_dir, inventory_path, notices_path, copyright_path):
    reviewed = {}
    for line in Path(inventory_path).read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        identity, sep, digest = line.partition("\t")
        if not sep or not re.fullmatch(r"[0-9a-f]{64}", digest) or identity in reviewed:
            die(
                f"{inventory_path}: invalid or duplicate inventory entry for {identity}"
            )
        reviewed[identity] = digest
    actual, crate_paths = copyright_inventory(vendor_dir)
    differences = [
        identity
        for identity in sorted(reviewed.keys() | actual.keys())
        if reviewed.get(identity) != actual.get(identity)
    ]
    if differences:
        die(f"{inventory_path}: review vendored notices for {', '.join(differences)}")
    raw = Path(notices_path).read_text(encoding="utf-8")
    notices = raw.strip()
    # Appended as is: smoke-test.sh finds them by comparing this file's bytes
    # with the end of the installed copyright file.
    if raw != notices + "\n":
        die(f"{notices_path}: must start with a stanza and end with one newline")
    if not notices.startswith("Files: rust-vendor/"):
        die(f"{notices_path}: expected DEP-5 stanzas for rust-vendor/")
    paths = {
        path
        for field in re.findall(
            r"^Files:([^\n]*(?:\n[ \t][^\n]*)*)", notices, re.MULTILINE
        )
        for path in field.split()
    }
    if missing := sorted(crate_paths - paths):
        die(f"{notices_path}: notices do not cover {', '.join(missing)}")
    copyright = Path(copyright_path)
    original = copyright.read_text(encoding="utf-8").rstrip()
    copyright.write_text(f"{original}\n\n{raw}", encoding="utf-8")


def version_key(v):
    return tuple(int(x) for x in re.findall(r"\d+", v)[:3])


def msrv(vendor_dir, root_manifest_path):
    with open(root_manifest_path, "rb") as f:
        root = tomllib.load(f).get("package", {})
    best = (
        str(root.get("rust-version", "0")),
        f"{root.get('name', '?')}@{root.get('version', '?')}",
    )
    for _, name, version, manifest in vendored_crates(vendor_dir):
        rv = manifest.get("package", {}).get("rust-version")
        if isinstance(rv, str) and version_key(rv) > version_key(best[0]):
            best = (rv, f"{name}@{version}")
    print(f"{best[0]} {best[1]}")


# --- debian/control and debian/rules -------------------------------------------


def split_relations(value):
    # Comment lines may sit between a field's continuation lines; dpkg ignores them.
    lines = [line for line in value.split("\n") if not line.startswith("#")]
    return [r.strip() for r in " ".join(lines).split(",") if r.strip()]


def relation_names(relation):
    """Package names in one relation, which may be an alternative (a | b)."""
    return [
        re.split(r"[\s(:\[<]", alt.strip(), maxsplit=1)[0]
        for alt in relation.split("|")
    ]


def format_relations(relations):
    """wrap-and-sort layout: an empty first line, then one relation per line."""
    return "".join(f"\n {r}," for r in relations).rstrip(",")


# Debian Policy 5.6.1.
PACKAGE_NAME_RE = re.compile(r"[a-z0-9][a-z0-9+.-]+")


def rewrite_control(
    control_path,
    toolchain,
    vendored_sources,
    build_depends="",
    *,
    archive_crates=True,
    trixie_msrv="",
):
    """Edit the source paragraph only; binary paragraphs stay as Debian wrote them.

    archive_crates=False is for packaging written for a vendored build: it must
    have no archive crates to drop.
    """
    extra = build_depends.split()
    for name in extra:
        if not PACKAGE_NAME_RE.fullmatch(name):
            die(f"invalid package name in BUILD_DEPENDS: {name!r}")
    text = Path(control_path).read_text(encoding="utf-8")
    source, sep, rest = text.partition("\n\n")
    lines = source.split("\n")
    first = next((line for line in lines if not line.startswith("#")), "")
    if not first.startswith("Source:"):
        die(f"{control_path}: the first paragraph is not the source paragraph")

    # Fields as (name, raw value) in order; continuation lines stay in the
    # value, and so do comment lines between them (Policy 5.2 allows those).
    # A comment line's place depends on the next line, so it waits.
    fields, comments = [], []
    for line in lines:
        if line.startswith("#"):
            comments.append(line)
        elif line.startswith((" ", "\t")):
            if not fields or fields[-1][1] is None:
                die(f"{control_path}: continuation line outside a field: {line}")
            fields[-1][1] += "".join("\n" + c for c in comments) + "\n" + line
            comments = []
        else:
            fields += [[c, None] for c in comments]  # kept verbatim
            comments = []
            if ":" in line:
                name, value = line.split(":", 1)
                fields.append([name, value])
            elif line.strip():
                die(f"{control_path}: cannot parse source paragraph line: {line}")
    fields += [[c, None] for c in comments]
    names = [f[0].lower() for f in fields if f[1] is not None]
    if "xs-vendored-sources-rust" in names:
        die(
            f"{control_path}: already has XS-Vendored-Sources-Rust; not a Debian archive-crate package"
        )

    arch_field = (
        "build-depends-arch" if "build-depends-arch" in names else "build-depends"
    )
    build_dep_fields = ("build-depends", "build-depends-arch", "build-depends-indep")
    # An archive crate's librust-*-sys-dev package brings in the C library its
    # crate links. Without it, a vendored -sys crate may build the copy it
    # bundles and link that statically, which dh-cargo refuses.
    present = {
        n
        for f in fields
        if f[1] is not None and f[0].lower() in build_dep_fields
        for r in split_relations(f[1])
        for n in relation_names(r)
    }
    added = [n for n in dict.fromkeys(extra) if n not in present]
    removed, relaxed = [], []
    for field in fields:
        if field[1] is None:
            continue
        lname = field[0].lower()
        # apt-get build-dep installs all three, so each loses its crates.
        if lname not in build_dep_fields:
            continue
        kept = []
        for rel in split_relations(field[1]):
            names = relation_names(rel)
            if any(n.startswith("librust-") for n in names):
                removed.append(rel)
                continue
            if trixie_msrv and names in (
                ["dh-sequence-cargo"],
                ["cargo"],
                ["rustc"],
                ["libstd-rust-dev"],
            ):
                continue
            if toolchain and names in (["rustc"], ["libstd-rust-dev"]) and "(" in rel:
                # rustc-<toolchain> brings the compiler and std this builds with,
                # and vendoring checked it against every crate's rust-version; the
                # series' default rustc need not meet Debian's version.
                relaxed.append(rel)
                rel = re.sub(r"\s*\([^)]*\)", "", rel)
            kept.append(rel)
        if lname == "build-depends" and "cargo-auditable" not in [
            n for r in kept for n in relation_names(r)
        ]:
            # Ubuntu's cargo wrapper embeds the crate list in each binary.
            kept.append("cargo-auditable")
        if lname == arch_field:
            if trixie_msrv:
                kept += [f"rustc:native (>= {trixie_msrv})", "cargo:native (>= 1.97)"]
            if toolchain:
                kept += [f"rustc-{toolchain}:native", f"cargo-{toolchain}:native"]
            # rust-std-license.mk copies upstream Rust's notice from the source
            # of the toolchain that links std into each executable.
            if toolchain:
                kept.append(f"rust-{toolchain}-src")
            elif trixie_msrv:
                # Trixie has its own rust-src, older than the backport's rustc.
                kept.append(f"rust-src (>= {trixie_msrv})")
            else:
                kept.append("rust-src")
            kept += added
        field[1] = format_relations(kept)
    if archive_crates and not removed:
        die(
            f"{control_path}: no librust-*-dev build dependencies found; is this a debcargo package?"
        )
    if not archive_crates and removed:
        die(
            f"{control_path}: names archive crates ({', '.join(removed)}), which a vendored build does not use"
        )
    # A field left with no relations is not valid; drop it.
    fields = [f for f in fields if f[1] is None or f[1].strip()]
    fields.append(["XS-Vendored-Sources-Rust", " " + vendored_sources])

    out = "\n".join(f[0] if f[1] is None else f"{f[0]}:{f[1]}" for f in fields)
    Path(control_path).write_text(out + sep + rest, encoding="utf-8")
    if archive_crates:
        print(
            f"dropped {len(removed)} archive crate build dependencies",
            file=sys.stderr,
        )
    if added:
        print(f"added for vendored -sys crates: {', '.join(added)}", file=sys.stderr)
    if relaxed:
        print(
            f"rustc-{toolchain} meets these instead: {', '.join(relaxed)}",
            file=sys.stderr,
        )


def rewrite_control_trixie(control_path, vendor_dir, msrv):
    # apt-get build-dep keeps Trixie's own candidates (rustc and rust-src 1.85)
    # and will not pick a backport to meet these predicates: the backports'
    # rustc, cargo and rust-src satisfy them because rust-vendor.sh installs them
    # in the same container first. A builder without them fails here instead of
    # building with 1.85. The binary records the Rust source version it used.
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", msrv):
        die(f"invalid minimum Rust version: {msrv}")
    if version_key(msrv) < version_key("1.97"):
        msrv = "1.97"
    vendored = sorted(
        f"{name}@{version}" for _, name, version, _ in vendored_crates(vendor_dir)
    )
    if not vendored:
        die("no vendored crate has code; vendoring failed")
    rewrite_control(control_path, "", ", ".join(vendored), trixie_msrv=msrv)


RULES_MARKER = "# ubuntu-backports: vendored Rust build"
# rust-vendor.sh copies packaging/rust/rust-std-license.mk here; it defines
# this target.
STD_LICENSE_MK = "debian/rust-std-license.mk"
STD_LICENSE_TARGET = "execute_after_dh_installdocs"


def std_license_lines(rules_path, text):
    if STD_LICENSE_MK in text:
        die(f"{rules_path}: already includes {STD_LICENSE_MK}")
    # A rule line: GNU Make allows leading spaces and several targets; a
    # tab-led line is a recipe, and := or ::= assigns a variable.
    other = r"[^\s:=#]+"
    defines_target = re.compile(
        rf"^ *(?:{other}[ \t]+)*{re.escape(STD_LICENSE_TARGET)}(?:[ \t]+{other})*[ \t]*::?(?!:?=)",
        re.MULTILINE,
    )
    if defines_target.search(text):
        die(
            f"{rules_path}: already defines {STD_LICENSE_TARGET}; add {STD_LICENSE_MK}'s recipe to it by hand"
        )
    return [
        "# Each binary package ships the Rust standard library's notices.",
        f"include {STD_LICENSE_MK}",
    ]


def add_std_license(rules_path):
    """For rules written for a vendored build, such as a Trixie rules file."""
    text = Path(rules_path).read_text(encoding="utf-8")
    head, _, body = text.partition("\n")
    if not head.startswith("#!"):
        die(f"{rules_path}: expected a #! line")
    lines = std_license_lines(rules_path, text)
    Path(rules_path).write_text(
        head + "\n" + "\n".join(lines) + "\n" + body, encoding="utf-8"
    )


def rewrite_rules(rules_path, toolchain):
    text = Path(rules_path).read_text(encoding="utf-8")
    if not re.search(r"--buildsystem[= ]cargo\b", text):
        die(
            f"{rules_path}: does not use dh's cargo buildsystem; vendored mode supports only that"
        )
    if "CARGO_VENDOR_DIR" in text or RULES_MARKER in text:
        die(f"{rules_path}: already configures vendoring")
    if "DH_ALWAYS_EXCLUDE" in text:
        die(
            f"{rules_path}: already sets DH_ALWAYS_EXCLUDE; merge rust-vendor/ into it by hand"
        )
    lines = [
        RULES_MARKER,
        f"# Crates come from {VENDOR_DIR}/ (the orig-{VENDOR_DIR} tarball, vendored",
        "# from upstream's Cargo.lock), not from the archive's librust-*-dev packages.",
        f"export CARGO_VENDOR_DIR = {VENDOR_DIR}",
        "export CARGO_NET_OFFLINE = true",
        # debhelper passes this to every dh command as -X; dh_clean then skips
        # matching paths. Its default patterns (*.orig, *.rej, *~, ...) would
        # otherwise delete the Cargo.toml.orig that every crates.io crate ships.
        "# Keep dh_clean out of the crates: their checksums cover Cargo.toml.orig.",
        f"export DH_ALWAYS_EXCLUDE = {VENDOR_DIR}/",
        "export UBUNTU_ENABLE_CARGO_AUDITABLE = 1",
        *std_license_lines(rules_path, text),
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
    Path(rules_path).write_text(
        head + nl + "\n".join(lines) + "\n" + body, encoding="utf-8"
    )


# --- CLI -------------------------------------------------------------------------


COMMANDS = {
    "lock-subset": (lock_subset, 2),
    "licenses": (licenses, 1),
    "copyright-inventory": (print_copyright_inventory, 1),
    "add-copyright": (add_copyright, 4),
    "msrv": (msrv, 2),
    "rewrite-control": (rewrite_control, (3, 4)),
    "rewrite-control-trixie": (rewrite_control_trixie, 3),
    "rewrite-own-control": (
        lambda control, toolchain, vendored, build_depends="": rewrite_control(
            control, toolchain, vendored, build_depends, archive_crates=False
        ),
        (3, 4),
    ),
    "rewrite-rules": (rewrite_rules, 2),
    "add-std-license": (add_std_license, 1),
}


def main(argv):
    arity = COMMANDS[argv[1]][1] if len(argv) >= 2 and argv[1] in COMMANDS else None
    low, high = arity if isinstance(arity, tuple) else (arity, arity)
    if arity is None or not low <= len(argv) - 2 <= high:
        die(
            "usage: rust_vendor.py "
            + "|".join(COMMANDS)
            + " ARGS... (see the module docstring)"
        )
    COMMANDS[argv[1]][0](*argv[2:])


if __name__ == "__main__":
    main(sys.argv)
