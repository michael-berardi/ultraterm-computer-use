#!/bin/sh
# C compiler for Linux arm64 builds on hosts without a cross toolchain: gcc from a Debian arm64 container.
# The host's home and temp folders are mounted at the same paths, so compiler arguments need no rewriting.
exec docker run --rm --platform linux/arm64 -u "$(id -u):$(id -g)" \
  -v "$HOME:$HOME" -v /private:/private -v /var/folders:/var/folders -w "$(pwd)" gcc:11-bullseye "${UTCU_CROSS_TOOL:-gcc}" "$@"
