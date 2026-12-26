#!/bin/sh
# C compiler for Linux arm64 builds on hosts without a cross toolchain: gcc from a Debian arm64 container.
# Runs under Linack when installed, else Docker (CONTAINER_ENGINE=docker|linack chooses).
# The host's home and temp folders are mounted at the same paths, so compiler arguments need no rewriting.
engine="${CONTAINER_ENGINE:-}"
if [ -z "$engine" ]; then engine=docker; ! command -v linack >/dev/null 2>&1 || engine=linack; fi
exec "$engine" run --rm --platform linux/arm64 -u "$(id -u):$(id -g)" \
  -v "$HOME:$HOME" -v /private:/private -v /var/folders:/var/folders -w "$(pwd)" gcc:11-bullseye "${UTCU_CROSS_TOOL:-gcc}" "$@"
