# Included by the debian/rules of vendored Rust builds (see README "Rust
# packages"). rustc links the Rust standard library into every executable,
# and its MIT terms ask copies to carry its notices. Each binary package gets
# them in /usr/share/doc/<package>/rust/:
# - copyright: Ubuntu's, from libstd-rust-<version>-dev, the package whose
#   rlibs the build links. It has the MIT terms, and covers the crates linked
#   into std, but credits "The Rust Project Developers".
# - upstream/COPYRIGHT: upstream Rust's notice, "Copyright (c) The Rust
#   Project Contributors", from rust-<version>-src, which links it into the
#   toolchain's sysroot; rust_vendor.py adds it to the build dependencies.
#   That package drops upstream's LICENSE-* files. (A subdirectory: COPYRIGHT
#   and copyright are one file on a case-insensitive filesystem.)
# Both come from the rustc on PATH: the series' default, or RUST_TOOLCHAIN's.
execute_after_dh_installdocs:
	set -e; \
	rlib=$$(ls "$$(rustc --print target-libdir)"/libstd-*.rlib | head -n1); \
	pkg=$$(dpkg-query -S "$$rlib" | cut -d: -f1); \
	src="$$(rustc --print sysroot)/lib/rustlib/src/rust"; \
	for f in "/usr/share/doc/$$pkg/copyright" "$$src/COPYRIGHT"; do \
		test -f "$$f" || { echo "rust-std-license.mk: missing $$f" >&2; exit 1; }; \
	done; \
	for p in $$(dh_listpackages -a); do \
		d="debian/$$p/usr/share/doc/$$p/rust"; \
		install -D -m 0644 "/usr/share/doc/$$pkg/copyright" "$$d/copyright"; \
		install -D -m 0644 "$$src/COPYRIGHT" "$$d/upstream/COPYRIGHT"; \
	done
