#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

"${repo_root}/scripts/check-docs.sh"
"${repo_root}/scripts/check-repo-hygiene.sh"

while IFS= read -r file; do
  bash -n "$file"
done < <(find "${repo_root}/scripts" -type f -name '*.sh' | sort)

(
  cd "${repo_root}/apps/UltraTermComputerUseLinux"
  python3 -m unittest -v runtime_test.py
)

if command -v go >/dev/null 2>&1; then
  (
    cd "${repo_root}/apps/UltraTermComputerUseWindows"
    go test ./...
  )
  (
    cd "${repo_root}/apps/UltraTermComputerUseLinux"
    go test ./...
  )
fi

(
  cd "${repo_root}/clack"
  clack verify --strict .
  clack test .
)
python3 "${repo_root}/test/test_contracts.py" -v
bash "${repo_root}/scripts/tests/install-dsh-mcp.test.sh"

if command -v swift >/dev/null 2>&1 && [[ "$(uname -s)" == Darwin ]]; then
  (cd "${repo_root}" && swift build && swift test)
fi

echo "Validation passed"
