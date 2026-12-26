# Sourced. release_slug <repo-root> prints owner/repo from ULTRATERM_COMPUTER_USE_RELEASE_REPO or the origin
# remote (https and ssh GitHub forms, with or without .git), or nothing when neither names a real repository.
release_slug() {
  local slug="${ULTRATERM_COMPUTER_USE_RELEASE_REPO:-}"
  if [[ -z "$slug" ]]; then
    slug="$(git -C "$1" remote get-url origin 2>/dev/null |
      sed -E -n 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/?$#\2/\3#p' |
      sed 's#\.git$##')" || true
  fi
  if printf '%s\n' "$slug" | grep -Eq '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' && [[ "$slug" != your-org/* ]]; then
    printf '%s\n' "$slug"
  fi
}
