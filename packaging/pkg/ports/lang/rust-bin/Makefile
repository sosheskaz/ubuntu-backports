PORTNAME=	rust-bin
DISTVERSION=	1.99.1
CATEGORIES=	lang
MASTER_SITES=	https://static.rust-lang.org/dist/2026-10-15/
DISTFILES=	${_COMPONENTS:@component@${component}-${DISTVERSION}-${_RUST_TARGET}${EXTRACT_SUFX}@}
DIST_SUBDIR=	rust-bin

MAINTAINER=	ericmiller@users.noreply.github.com
COMMENT=	Upstream Rust compiler and Cargo for building OPNsense packages
WWW=		https://www.rust-lang.org/

LICENSE=	APACHE20 MIT
LICENSE_COMB=	dual
LICENSE_FILE_APACHE20=	${WRKSRC}/LICENSE-APACHE
LICENSE_FILE_MIT=	${WRKSRC}/LICENSE-MIT

CONFLICTS_INSTALL=	rust rust-nightly
ONLY_FOR_ARCHS=	amd64
ONLY_FOR_ARCHS_REASON=	uses the pinned FreeBSD amd64 Rust distribution

USES=		tar:xz
NO_BUILD=	yes
WRKSRC=		${WRKDIR}/rustc-${DISTVERSION}-${_RUST_TARGET}

_RUST_TARGET=	x86_64-unknown-freebsd
_COMPONENTS=	cargo rustc rust-std

# Keep the same paths as lang/rust so Cargo and the port license hooks
# can use the compiler from this package without conditional paths.
do-install:
.for component in ${_COMPONENTS}
	cd ${WRKDIR}/${component}-${DISTVERSION}-${_RUST_TARGET} && ${SH} install.sh \
		--prefix="${STAGEDIR}${PREFIX}" --disable-ldconfig
.endfor
	# pkg owns file registration and removal for the staged compiler.
	${RM} ${STAGEDIR}${PREFIX}/lib/rustlib/components \
		${STAGEDIR}${PREFIX}/lib/rustlib/install.log \
		${STAGEDIR}${PREFIX}/lib/rustlib/manifest-* \
		${STAGEDIR}${PREFIX}/lib/rustlib/rust-installer-version \
		${STAGEDIR}${PREFIX}/lib/rustlib/uninstall.sh
	cd ${STAGEDIR}${PREFIX} && ${FIND} . -not -type d | \
		${SED} -E -e 's,^\./,,' -e 's,^(share/man/man[1-9]/.*\.[0-9]),\1.gz,' | \
		LC_ALL=C ${SORT} >> ${TMPPLIST}

.include <bsd.port.mk>
