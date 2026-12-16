#!/usr/bin/env bash
# Exercise release publication and staging through the publisher entry point.
set -euo pipefail
cd "$(dirname "$0")/.."
exec uv run --locked python3 tests/pkg-publisher.py
