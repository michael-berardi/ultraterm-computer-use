#!/usr/bin/env bash
# Build the Clack command line (clack/) for one platform.
# Usage: build-cli.sh <darwin|linux|windows> <arm64|amd64|universal> <output-file>
# The release repository slug is stamped from ULTRATERM_COMPUTER_USE_RELEASE_REPO or the origin remote.
# Linux arm64 needs aarch64-linux-gnu-gcc, or Linack/Docker (scripts/linux-arm64-cc.sh); CC overrides either.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
platform="${1:?usage: build-cli.sh <darwin|linux|windows> <arch> <output-file>}"
arch="${2:?missing arch}"
output="${3:?missing output file}"
placeholder="your-org/ultraterm-computer-use"
command -v clack >/dev/null 2>&1 || { echo "build-cli: clack 0.10.13 or newer is required" >&2; exit 1; }

plugin_version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$repo_root/plugins/ultraterm-computer-use/.codex-plugin/plugin.json")"
grep -qx "version = \"$plugin_version\"" "$repo_root/clack/clack.toml" ||
  { echo "build-cli: clack/clack.toml version does not match the plugin version $plugin_version" >&2; exit 1; }

# shellcheck source=release-slug.sh
source "$repo_root/scripts/release-slug.sh"
slug="$(release_slug "$repo_root")"

mkdir -p "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd)/$(basename "$output")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/utcu-cli.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp "$repo_root/clack/clack.toml" "$stage/"
cp -R "$repo_root/clack/src" "$stage/src"
[[ -d "$repo_root/clack/platform" ]] && cp -R "$repo_root/clack/platform" "$stage/platform"
if [[ -n "$slug" ]]; then
  sed "s#$placeholder#$slug#" "$repo_root/clack/src/update.cl" > "$stage/src/update.cl"
fi

build() { # build <triple> <out>
  (cd "$stage" && clack build --release --strict --target "$1" -o "$2" . >&2)
}

case "$platform-$arch" in
  darwin-arm64) build aarch64-apple-darwin "$output" ;;
  darwin-amd64) build x86_64-apple-darwin "$output" ;;
  darwin-universal)
    build aarch64-apple-darwin "$stage/cli-arm64"
    build x86_64-apple-darwin "$stage/cli-amd64"
    lipo -create "$stage/cli-arm64" "$stage/cli-amd64" -output "$output" ;;
  linux-amd64) build x86_64-unknown-linux-gnu "$output" ;;
  linux-arm64)
    if [[ -z "${CC:-}" ]] && ! command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 && [[ "$(uname -m)" != aarch64 ]]; then
      export CC="$repo_root/scripts/linux-arm64-cc.sh"
      # Container VMs may share the home folder but not macOS temp folders, so compile inside the home folder.
      rm -rf "$stage"
      mkdir -p "$HOME/.cache"
      stage="$(mktemp -d "$HOME/.cache/utcu-cli.XXXXXX")"
      mkdir -p "$stage/tmp" && export TMPDIR="$stage/tmp"
      # Clack accepts a cross gcc only by its target-prefixed name, and then uses the `ar` with the same prefix.
      for tool in gcc ar; do
        printf '#!/bin/sh\nUTCU_CROSS_TOOL=%s exec "%s" "$@"\n' "$tool" "$CC" > "$stage/aarch64-linux-gnu-$tool"
        chmod 755 "$stage/aarch64-linux-gnu-$tool"
      done
      export CC="$stage/aarch64-linux-gnu-gcc"
      cp "$repo_root/clack/clack.toml" "$stage/" && cp -R "$repo_root/clack/src" "$stage/src"
      [[ -d "$repo_root/clack/platform" ]] && cp -R "$repo_root/clack/platform" "$stage/platform"
      [[ -z "$slug" ]] || sed "s#$placeholder#$slug#" "$repo_root/clack/src/update.cl" > "$stage/src/update.cl"
    fi
    build aarch64-unknown-linux-gnu "$stage/cli"
    cp "$stage/cli" "$output" ;;
  # Windows on Arm runs the x64 command line under its built-in emulation; the native runtime stays arm64.
  windows-amd64|windows-arm64) build x86_64-pc-windows-gnu "$output" ;;
  *) echo "build-cli: unsupported target $platform-$arch" >&2; exit 1 ;;
esac
echo "$output"
