#!/usr/bin/env bash
# Source-checkout wrapper for `ultraterm-computer-use install-opencode-mcp` (builds the command line first).
set -euo pipefail
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$script_dir/cli.sh" install-opencode-mcp "$@"
