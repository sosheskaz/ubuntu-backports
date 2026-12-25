# Image for `mise run check:container`: build.yml's lint job (shellcheck,
# actionlint, zizmor, ruff and the script tests) on the Ubuntu release CI's
# runners use, with the tool versions pinned in .config/mise.toml.
FROM docker.io/jdxcode/mise:2026.12.12@sha256:3119e488a7f5f3b7eee6d31dda8ce7f78709bdc3c84c17619ee8c9dbcc59cd3e AS mise

FROM docker.io/library/ubuntu:resolute
# git: lint:shell lists files with it and the planner tests make scratch
# repositories. xz-utils: the vendoring tests build .tar.xz files. No curl, so
# a test that reaches past its fake curl to the network fails.
RUN apt-get update \
	&& DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates git jq xz-utils \
	&& rm -rf /var/lib/apt/lists/*
COPY --from=mise /usr/local/bin/mise /usr/local/bin/mise
ENV MISE_TRUSTED_CONFIG_PATHS=/tools:/work \
	MISE_YES=1 \
	UV_PROJECT_ENVIRONMENT=/opt/venv
WORKDIR /tools
COPY .config/mise.toml .config/mise.toml
# The lint job's tools (its install_args), not the whole toolset.
RUN mise install aqua:koalaman/shellcheck aqua:rhysd/actionlint aqua:zizmorcore/zizmor aqua:astral-sh/uv
COPY pyproject.toml uv.lock ./
RUN mise exec aqua:astral-sh/uv -- uv sync --locked
# As in CI: a tool missing from the image is an error, not a download.
ENV MISE_AUTO_INSTALL=false
WORKDIR /work
