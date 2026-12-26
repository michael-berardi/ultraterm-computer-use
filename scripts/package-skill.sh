#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
skill_name="ultraterm-computer-use"
skill_dir="${repo_root}/skills/${skill_name}"
dist_dir="${repo_root}/dist/skills"
zip_path="${dist_dir}/${skill_name}-skill.zip"
skill_path="${dist_dir}/${skill_name}.skill"
manifest_path="${dist_dir}/package-manifest.json"

if ! command -v zip >/dev/null 2>&1; then
  echo "zip is required to package the skill" >&2
  exit 1
fi

if ! command -v unzip >/dev/null 2>&1; then
  echo "unzip is required to validate the skill package" >&2
  exit 1
fi

if [[ ! -f "${skill_dir}/SKILL.md" ]]; then
  echo "missing skill entrypoint: ${skill_dir}/SKILL.md" >&2
  exit 1
fi

python3 - "${skill_dir}/SKILL.md" <<'PY'
import re, sys
content = open(sys.argv[1], encoding="utf-8").read()
errors = []
if not content.startswith("---\n"):
    errors.append("SKILL.md must start with YAML frontmatter")
if not re.search(r"^name:\s*ultraterm-computer-use\s*$", content, re.M):
    errors.append("SKILL.md frontmatter must include name: ultraterm-computer-use")
if not re.search(r"^description:\s*\S", content, re.M):
    errors.append("SKILL.md frontmatter must include a non-empty description")
if errors:
    sys.exit("\n".join(errors))
PY

rm -rf "${dist_dir}"
mkdir -p "${dist_dir}"

(
  cd "${repo_root}/skills"
  zip -q -r "${zip_path}" "${skill_name}"
)
cp "${zip_path}" "${skill_path}"

python3 - "${zip_path}" "${skill_path}" "${manifest_path}" <<'PY'
import datetime, hashlib, json, sys
zip_path, skill_path, manifest_path = sys.argv[1:]
digest = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
payload = {
    "name": "ultraterm-computer-use",
    "rootDirectory": "ultraterm-computer-use",
    "artifacts": {"zip": zip_path, "skill": skill_path},
    "sha256": {"zip": digest(zip_path), "skill": digest(skill_path)},
    "generatedAtUtc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
}
if payload["sha256"]["zip"] != payload["sha256"]["skill"]:
    sys.exit("ultraterm-computer-use-skill.zip and ultraterm-computer-use.skill must contain identical bytes")
open(manifest_path, "w").write(json.dumps(payload, indent=2) + "\n")
PY

if ! cmp -s "${zip_path}" "${skill_path}"; then
  echo "ultraterm-computer-use-skill.zip and ultraterm-computer-use.skill differ" >&2
  exit 1
fi

has_skill_entrypoint=0
entry_count=0
while IFS= read -r entry; do
  entry_count=$((entry_count + 1))
  if [[ "${entry}" != "${skill_name}/"* ]]; then
    echo "skill zip entry must be under ${skill_name}/: ${entry}" >&2
    exit 1
  fi
  if [[ "${entry}" == "${skill_name}/SKILL.md" ]]; then
    has_skill_entrypoint=1
  fi
done < <(unzip -Z1 "${zip_path}")

if [[ "${entry_count}" -eq 0 ]]; then
  echo "skill zip is empty" >&2
  exit 1
fi

if [[ "${has_skill_entrypoint}" -ne 1 ]]; then
  echo "skill zip is missing ${skill_name}/SKILL.md" >&2
  exit 1
fi

echo "${zip_path}"
echo "${skill_path}"
