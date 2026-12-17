MASTER_SITES=	https://github.com/sosheskaz/${PORTNAME}/releases/download/v${DISTVERSION}/
DISTNAME=	${PORTNAME}_${DISTVERSION}_source
WRKSRC=		${WRKDIR}/${PORTNAME}-${DISTVERSION}

MAINTAINER=	ericmiller@users.noreply.github.com
LICENSE_FILE=	${WRKSRC}/LICENSE

# The release archive includes vendor/. The build uses its pinned dependencies
# offline and the versioned Go compiler from the same ports tree.
USES=		go:1.27,no_targets
CGO_ENABLED=	0

PLIST_FILES=	bin/${PORTNAME} \
		etc/bash_completion.d/${PORTNAME} \
		share/fish/vendor_completions.d/${PORTNAME}.fish \
		share/zsh/site-functions/_${PORTNAME}

do-build:
	cd ${WRKSRC} && ${SETENV} ${MAKE_ENV} ${GO_ENV} GO111MODULE=on GOPROXY=off \
		GOTOOLCHAIN=local ${GO_CMD} build -mod=vendor -trimpath \
		-ldflags="-X github.com/sosheskaz/${PORTNAME}/internal/version.version=${DISTVERSION}" \
		-o ${WRKDIR}/${PORTNAME} .

do-install:
	${INSTALL_PROGRAM} ${WRKDIR}/${PORTNAME} ${STAGEDIR}${PREFIX}/bin/
	${MKDIR} ${STAGEDIR}${PREFIX}/etc/bash_completion.d \
		${STAGEDIR}${PREFIX}/share/fish/vendor_completions.d \
		${STAGEDIR}${PREFIX}/share/zsh/site-functions
	${WRKDIR}/${PORTNAME} completion bash > ${STAGEDIR}${PREFIX}/etc/bash_completion.d/${PORTNAME}
	${WRKDIR}/${PORTNAME} completion fish > ${STAGEDIR}${PREFIX}/share/fish/vendor_completions.d/${PORTNAME}.fish
	${WRKDIR}/${PORTNAME} completion zsh > ${STAGEDIR}${PREFIX}/share/zsh/site-functions/_${PORTNAME}

BACKPORTS_NOTICE_DIR=	${WRKSRC}/vendor
BACKPORTS_NOTICE_RUNTIME=go
.include "${PORTSDIR}/Mk/sosheskaz-notices.mk"
