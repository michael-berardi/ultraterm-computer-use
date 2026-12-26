#!/usr/bin/env bash

set -euo pipefail

# These entry points select the release/dev payload by configuration, not variant.
# An inherited dev override could leave an old release bundle selected for delivery.
if [[ -n "${ULTRATERM_COMPUTER_USE_APP_VARIANT:-}" ]]; then
  echo 'ULTRATERM_COMPUTER_USE_APP_VARIANT is only supported by build-ultraterm-computer-use-app.sh; unset it before packaging or installing.' >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="debug"
rebuild="false"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --rebuild) rebuild="true"; shift ;;
    --configuration)
      configuration="${2:-}"
      [[ -n "${configuration}" ]] || { echo "--configuration requires a value" >&2; exit 1; }
      shift 2 ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 [--rebuild] [--configuration debug|release]" >&2
      exit 1 ;;
  esac
done

case "$(uname -s)" in
  Darwin)
    if [[ "${configuration}" == "release" ]]; then names=("UltraTerm Computer Use.app")
    else names=("UltraTerm Computer Use (Dev).app" "UltraTerm Computer Use.app"); fi
    find_payload() { local n; for n in "${names[@]}"; do [[ -d "${repo_root}/dist/$n" ]] && { printf '%s\n' "${repo_root}/dist/$n"; return; }; done; return 1; }
    payload="$(find_payload || true)"
    if [[ "${rebuild}" == "true" || -z "${payload}" ]]; then
      "${repo_root}/scripts/build-ultraterm-computer-use-app.sh" "${configuration}"
      payload="$(find_payload)"
    fi ;;
  Linux)
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; *) arch=arm64 ;; esac
    payload="${repo_root}/dist/linux/${arch}/ultraterm-computer-use"
    if [[ "${rebuild}" == "true" || ! -x "${payload}" ]]; then
      "${repo_root}/scripts/build-ultraterm-computer-use-linux.sh" --configuration "${configuration}" --arch "${arch}"
    fi ;;
  *) echo "Unsupported platform; on Windows run: ultraterm-computer-use install-codex-plugin" >&2; exit 1 ;;
esac

ULTRATERM_COMPUTER_USE_PAYLOAD="${payload}" exec "${repo_root}/scripts/cli.sh" install-codex-plugin
