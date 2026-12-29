#!/usr/bin/env bash
# Run the command line from this checkout, building it first. UTCU_CLI=<path> uses an existing build.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cli="${UTCU_CLI:-}"
if [[ -z "$cli" ]]; then
  command -v clack >/dev/null 2>&1 || { echo "clack 0.10.11 or newer is required to build the command line" >&2; exit 1; }
  cli="$repo_root/clack/.clack-out/ultraterm-computer-use-cli"
  (cd "$repo_root/clack" && clack build --release --strict -o "$cli" . >&2)
fi
ULTRATERM_COMPUTER_USE_ROOT="$repo_root" exec "$cli" "$@"
