#!/usr/bin/env bash
# Build the Linux and Windows release archives: the command line, the native runtime, plugin and skill files.
# Usage: release-package.sh [--skip-build] [--arch arm64|amd64]... [--out-dir <dir>]
set -euo pipefail

if [[ -n "${ULTRATERM_COMPUTER_USE_APP_VARIANT:-}" ]]; then
  echo 'ULTRATERM_COMPUTER_USE_APP_VARIANT is only supported by build-ultraterm-computer-use-app.sh; unset it before packaging or installing.' >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$repo_root/dist/release/archives"
skip_build=0
arches=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-build) skip_build=1; shift ;;
    --arch) arches+=("${2:?--arch needs a value}"); shift 2 ;;
    --out-dir) out="${2:?--out-dir needs a value}"; shift 2 ;;
    *) echo "release-package: unknown argument: $1" >&2; exit 1 ;;
  esac
done
[[ ${#arches[@]} -gt 0 ]] || arches=(arm64 amd64)

# shellcheck source=release-slug.sh
source "$repo_root/scripts/release-slug.sh"
slug="$(release_slug "$repo_root")"
[[ -n "$slug" ]] || { echo "release-package: cannot tell the GitHub owner/repo; set ULTRATERM_COMPUTER_USE_RELEASE_REPO=owner/repo (or add a GitHub origin remote)" >&2; exit 1; }
version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$repo_root/plugins/ultraterm-computer-use/.codex-plugin/plugin.json")"

mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/utcu-package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

for platform in linux windows; do
  for arch in "${arches[@]}"; do
    ext=""; [[ "$platform" == windows ]] && ext=".exe"
    if [[ "$skip_build" == 0 ]]; then
      "$repo_root/scripts/build-ultraterm-computer-use-$platform.sh" --configuration release --arch "$arch"
    fi
    native="$repo_root/dist/$platform/$arch/ultraterm-computer-use$ext"
    [[ -f "$native" ]] || { echo "release-package: missing native runtime $native" >&2; exit 1; }
    name="ultraterm-computer-use-$version-$platform-$arch"
    dir="$stage/$name"
    mkdir -p "$dir/bin" "$dir/plugins" "$dir/skills" "$dir/.agents"
    "$repo_root/scripts/build-cli.sh" "$platform" "$arch" "$dir/bin/ultraterm-computer-use$ext" >/dev/null
    cp "$native" "$dir/bin/ultraterm-computer-use-native$ext"
    cp -R "$repo_root/plugins/ultraterm-computer-use" "$dir/plugins/"
    cp -R "$repo_root/skills/ultraterm-computer-use" "$dir/skills/"
    cp -R "$repo_root/.agents/plugins" "$dir/.agents/"
    cp "$repo_root/LICENSE" "$repo_root/THIRD_PARTY_NOTICES.md" "$repo_root/PRIVACY.md" "$dir/"
    printf '%s\n' "$version" > "$dir/VERSION"
    find "$dir" -name .DS_Store -delete
    # Stamp the real owner/repo into shipped text files (binaries are stamped at compile time).
    { grep -rlI 'your-org/ultraterm-computer-use' "$dir" || true; } | while IFS= read -r file; do
      sed "s#your-org/ultraterm-computer-use#$slug#g" "$file" > "$file.stamped"
      cat "$file.stamped" > "$file"
      rm "$file.stamped"
    done
    if [[ "$platform" == linux ]]; then
      rm -f "$out/$name.tar.gz"
      COPYFILE_DISABLE=1 tar -czf "$out/$name.tar.gz" -C "$stage" "$name"
      echo "$out/$name.tar.gz"
    else
      rm -f "$out/$name.zip"
      (cd "$stage" && zip -qr "$out/$name.zip" "$name")
      echo "$out/$name.zip"
    fi
  done
done
