PORTNAME=	swys
DISTVERSION=	0.5.1
CATEGORIES=	sysutils

COMMENT=	System administration and cryptography utilities
WWW=		https://github.com/sosheskaz/swys
LICENSE=	APACHE20

.include "${PORTSDIR}/Mk/sosheskaz-go-release.mk"

PLIST_FILES+=	share/licenses/${PKGNAME}/LICENSING.md \
		share/licenses/${PKGNAME}/THIRD_PARTY_NOTICES.txt

post-install:
	${MKDIR} ${STAGEDIR}${PREFIX}/share/licenses/${PKGNAME}
	${INSTALL_DATA} ${WRKSRC}/LICENSING.md ${WRKSRC}/THIRD_PARTY_NOTICES.txt \
		${STAGEDIR}${PREFIX}/share/licenses/${PKGNAME}/

.include <bsd.port.mk>
