# Included by the debian/rules of vendored Rust builds (see README "Rust
# packages"). rustc links the Rust standard library into every executable,
# and its MIT terms ask copies to carry its notices. Each binary package gets
# them in /usr/share/doc/<package>/rust/:
# - copyright: the distribution's, from the package whose std rlibs the
#   build links (libstd-rust-<version>-dev on Ubuntu, libstd-rust-dev on
#   Debian). It has the MIT terms, and covers the crates linked into std, but
#   credits "The Rust Project Developers".
# - upstream/COPYRIGHT: upstream Rust's notice, "Copyright (c) The Rust
#   Project Contributors", from the Rust source package that links it into
#   the toolchain's sysroot (rust-<version>-src or rust-src); rust_vendor.py
#   adds it to the build dependencies. Ubuntu's drops upstream's LICENSE-*
#   files. (A subdirectory: COPYRIGHT and copyright are one file on a
#   case-insensitive filesystem.)
# Both come from the rustc on PATH: the series' default, RUST_TOOLCHAIN's, or
# Trixie's backport. Nothing ties the Rust source package's version to
# rustc's, so the build fails unless both come from the same source upload.
execute_after_dh_installdocs:
	set -e; \
	rlib=$$(ls "$$(rustc --print target-libdir)"/libstd-*.rlib | head -n1); \
	pkg=$$(dpkg-query -S "$$rlib" | cut -d: -f1); \
	src="$$(rustc --print sysroot)/lib/rustlib/src/rust"; \
	for f in "/usr/share/doc/$$pkg/copyright" "$$src/COPYRIGHT"; do \
		test -f "$$f" || { echo "rust-std-license.mk: missing $$f" >&2; exit 1; }; \
	done; \
	notice=$$(readlink -f "$$src/COPYRIGHT"); \
	std_from=$$(dpkg-query -W -f='$${source:Package} $${source:Version}' "$$pkg"); \
	notice_from=$$(dpkg-query -W -f='$${source:Package} $${source:Version}' "$$(dpkg-query -S "$$notice" | cut -d: -f1)"); \
	test "$$notice_from" = "$$std_from" || { \
		echo "rust-std-license.mk: $$notice is from $$notice_from, but std is from $$std_from" >&2; exit 1; }; \
	for p in $$(dh_listpackages -a); do \
		d="debian/$$p/usr/share/doc/$$p/rust"; \
		install -D -m 0644 "/usr/share/doc/$$pkg/copyright" "$$d/copyright"; \
		install -D -m 0644 "$$src/COPYRIGHT" "$$d/upstream/COPYRIGHT"; \
	done
