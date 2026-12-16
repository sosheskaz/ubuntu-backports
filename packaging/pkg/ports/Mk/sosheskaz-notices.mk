# Preserve notices under their source paths so identically named files remain
# attributable to the dependencies linked into the package.
post-stage:
	@set -e; \
	dest=${STAGEDIR}${PREFIX}/share/licenses/${PKGNAME}/dependencies; \
	cd ${BACKPORTS_NOTICE_DIR}; \
	${FIND} . -type f ! -name '*.go' \( -iname 'license*' -o -iname 'licence*' -o -iname 'copying*' -o -iname 'notice*' \) \
		> ${WRKDIR}/backports-notices; \
	LC_ALL=C ${SORT} ${WRKDIR}/backports-notices | while IFS= read -r notice; do \
		file=$${notice#./}; \
		${MKDIR} "$$dest/$$(dirname "$$file")"; \
		${INSTALL_DATA} "$$notice" "$$dest/$$file"; \
		${ECHO_CMD} "share/licenses/${PKGNAME}/dependencies/$$file" >> ${TMPPLIST}; \
	done
.if ${BACKPORTS_NOTICE_RUNTIME} == go
	@set -e; \
	goroot=$$("${GO_CMD}" env GOROOT); \
	dest=share/licenses/${PKGNAME}/go-LICENSE; \
	${MKDIR} ${STAGEDIR}${PREFIX}/share/licenses/${PKGNAME}; \
	${INSTALL_DATA} "$$goroot/LICENSE" "${STAGEDIR}${PREFIX}/$$dest"; \
	${ECHO_CMD} "$$dest" >> ${TMPPLIST}
.elif ${BACKPORTS_NOTICE_RUNTIME} == rust
	@set -e; \
	${MKDIR} ${STAGEDIR}${PREFIX}/share/licenses/${PKGNAME}; \
	for license in MIT APACHE20; do \
		dest=share/licenses/${PKGNAME}/rust-$$license; \
		${INSTALL_DATA} ${LOCALBASE}/share/licenses/rust-*/$$license "${STAGEDIR}${PREFIX}/$$dest"; \
		${ECHO_CMD} "$$dest" >> ${TMPPLIST}; \
	done
.endif
