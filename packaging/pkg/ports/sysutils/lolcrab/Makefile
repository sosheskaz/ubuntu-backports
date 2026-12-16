PORTNAME=	lolcrab
DISTVERSION=	0.4.1
CATEGORIES=	sysutils
MASTER_SITES=	https://static.crates.io/crates/lolcrab/
DISTFILES=	${DISTNAME}.crate
EXTRACT_SUFX=	.crate

MAINTAINER=	ericmiller@users.noreply.github.com
COMMENT=	Colour text with rainbow gradients and noise
WWW=		https://github.com/mazznoer/lolcrab
LICENSE=	MIT APACHE20
LICENSE_COMB=	dual
LICENSE_FILE_MIT=	${WRKSRC}/LICENSE
LICENSE_FILE_APACHE20=	${WRKSRC}/LICENSE

USES=		cargo
PLIST_FILES=	bin/lolcrab

BACKPORTS_NOTICE_DIR=	${CARGO_VENDOR_DIR}
BACKPORTS_NOTICE_RUNTIME=rust
.include "${PORTSDIR}/Mk/sosheskaz-notices.mk"
.include <bsd.port.mk>
