# Included by the debian/rules of vendored Rust builds (see README "Rust
# packages"). rustc links the Rust standard library into every executable,
# and its MIT terms ask copies to carry its notices. Ubuntu keeps them in the
# copyright file of libstd-rust-<version>-dev, the package whose rlibs the
# build links, so take it from whichever package owns the libstd rlib of the
# rustc on PATH: the series' default, or RUST_TOOLCHAIN's.
execute_after_dh_installdocs:
	set -e; \
	rlib=$$(ls "$$(rustc --print target-libdir)"/libstd-*.rlib | head -n1); \
	pkg=$$(dpkg-query -S "$$rlib" | cut -d: -f1); \
	test -f "/usr/share/doc/$$pkg/copyright"; \
	for p in $$(dh_listpackages -a); do \
		install -D -m 0644 "/usr/share/doc/$$pkg/copyright" "debian/$$p/usr/share/doc/$$p/rust/copyright"; \
	done
