#!/bin/sh
# UltraTerm Computer Use installer:  curl -fsSL https://github.com/your-org/ultraterm-computer-use/releases/latest/download/install.sh | sh
# Linux: downloads the release archive for this CPU, checks its SHA-256, installs it under one folder in your home,
# and puts `ultraterm-computer-use` on your PATH. No runtime or package manager is needed.
# macOS: the signed UltraTerm-Computer-Use.pkg is the supported route; this script points at it and installs nothing.
# Environment: UTCU_HOME (default ~/.ultraterm-computer-use), UTCU_BIN_DIR (default ~/.local/bin),
# UTCU_VERSION (pin a version, e.g. 0.12.0), UTCU_RELEASE_BASE (override the download base URL, used by tests).
set -eu

REPO="your-org/ultraterm-computer-use"
HOME_DIR="${UTCU_HOME:-$HOME/.ultraterm-computer-use}"
case "$HOME_DIR" in /*) ;; *) HOME_DIR="$(pwd)/$HOME_DIR" ;; esac
APP="$HOME_DIR/app"
BIN_DIR="${UTCU_BIN_DIR:-}"
if [ -z "$BIN_DIR" ]; then
  # An update keeps the command where it already is.
  found=$(command -v ultraterm-computer-use 2>/dev/null || true)
  if [ -n "$found" ] && grep -qF "$HOME_DIR/app/" "$found" 2>/dev/null; then BIN_DIR=$(dirname "$found")
  else BIN_DIR="$HOME/.local/bin"; fi
fi
case "$BIN_DIR" in /*) ;; *) BIN_DIR="$(pwd)/$BIN_DIR" ;; esac
if [ -n "${UTCU_RELEASE_BASE:-}" ]; then BASE="$UTCU_RELEASE_BASE"
elif [ -n "${UTCU_VERSION:-}" ]; then BASE="https://github.com/$REPO/releases/download/v${UTCU_VERSION#v}"
else BASE="https://github.com/$REPO/releases/latest/download"; fi

say() { printf '%s\n' "$*"; }
die() { printf 'ultraterm-computer-use install: %s\n' "$*" >&2; exit 1; }

main() {
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      say "Usage: install.sh"
      say "Linux: installs the release under $HOME_DIR."
      say "macOS: prints the signed .pkg installer route."
      exit 0 ;;
    *) die "unknown option: $arg (supported: --help)" ;;
  esac
done

# An unstamped source copy would download from an account anyone can register. The stamp replaces only the full
# placeholder slug above, never this owner-wildcard pattern.
case "$REPO" in your-org/*) [ -n "${UTCU_RELEASE_BASE:-}" ] || die "this install.sh is a source template, not a release asset; use the install.sh attached to a GitHub release" ;; esac

case "$(uname -s)" in
  Linux) ;;
  Darwin)
    say "On macOS, UltraTerm Computer Use ships as a signed and notarized installer package."
    say "Install it with the signed route (verifies checksum, signature, and notarization):"
    say "  f=\$(mktemp) && curl -fsSLo \"\$f\" $BASE/install-ultraterm-computer-use.sh && bash \"\$f\"; rm -f \"\$f\""
    say "Nothing was installed."
    exit 0 ;;
  *) die "unsupported system $(uname -s); on Windows use install.ps1" ;;
esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; arm64|aarch64) arch=arm64 ;; *) die "unsupported CPU $(uname -m)" ;; esac
ls /lib/ld-musl-* >/dev/null 2>&1 && ! ls /lib*/ld-linux-* >/dev/null 2>&1 && die "this system uses musl (Alpine); the release needs glibc"

if command -v curl >/dev/null 2>&1; then fetch() { curl -fsSL --retry 3 -o "$2" "$1" || die "download failed: $1"; }
elif command -v wget >/dev/null 2>&1; then fetch() { wget -q -O "$2" "$1" || die "download failed: $1"; }
else die "needs curl or wget; install one with your package manager (for example: apt-get install curl)"; fi
command -v tar >/dev/null 2>&1 || die "needs tar; install it with your package manager (for example: apt-get install tar)"
if command -v sha256sum >/dev/null 2>&1; then sha256() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }
else die "needs sha256sum or shasum"; fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/utcu-install.XXXXXX") || die "cannot create a temporary folder"
trap 'rm -rf "$TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

say "Downloading UltraTerm Computer Use release info..."
fetch "$BASE/SHA256SUMS" "$TMP/SHA256SUMS"
if [ -n "${UTCU_VERSION:-}" ]; then
  ARCHIVE="ultraterm-computer-use-${UTCU_VERSION#v}-linux-$arch.tar.gz"
else
  ARCHIVE=$(awk -v a="$arch" '{ f=$2; sub(/^\*/, "", f); if (f ~ ("^ultraterm-computer-use-[0-9]+\\.[0-9]+\\.[0-9]+-linux-" a "\\.tar\\.gz$")) print f }' "$TMP/SHA256SUMS")
  count=$(printf '%s\n' "$ARCHIVE" | grep -c . || true)
  [ "$count" -eq 1 ] || die "SHA256SUMS lists $count archives for linux-$arch; set UTCU_VERSION to pick one"
fi
VERSION=${ARCHIVE#ultraterm-computer-use-}; VERSION=${VERSION%-linux-"$arch".tar.gz}
want=$(awk -v n="$ARCHIVE" '{ f=$2; sub(/^\*/, "", f); if (f == n) print $1 }' "$TMP/SHA256SUMS")
[ -n "$want" ] || die "no checksum for $ARCHIVE in SHA256SUMS"
fetch "$BASE/$ARCHIVE" "$TMP/$ARCHIVE"
[ "$(sha256 "$TMP/$ARCHIVE")" = "$want" ] || die "checksum mismatch for $ARCHIVE; nothing was installed"
tar -xzf "$TMP/$ARCHIVE" -C "$TMP" || die "cannot unpack the download"
STAGE="$TMP/ultraterm-computer-use-$VERSION-linux-$arch"
[ -f "$STAGE/bin/ultraterm-computer-use" ] || die "the download is not an UltraTerm Computer Use release; nothing was changed"

# Never overwrite a command this installer (or its npm-based predecessor) did not write.
SHIM="$BIN_DIR/ultraterm-computer-use"
if [ -e "$SHIM" ] || [ -L "$SHIM" ]; then
  if ! grep -qE 'UTCU_SHIM|UTCU_NPM_SHIM' "$SHIM" 2>/dev/null; then
    if grep -q 'ULTRATERM_COMPUTER_USE_MANAGED_SHIM' "$SHIM" 2>/dev/null; then
      die "the signed macOS installer already manages $SHIM; remove that shim first or set UTCU_BIN_DIR to another folder"
    fi
    die "refusing to replace existing command at $SHIM (not written by this installer); remove it first or set UTCU_BIN_DIR to another folder"
  fi
fi

say "Installing UltraTerm Computer Use $VERSION..."
chmod 755 "$STAGE/bin/ultraterm-computer-use" "$STAGE/bin/ultraterm-computer-use-native"
got=$("$STAGE/bin/ultraterm-computer-use" --version 2>&1 </dev/null) || die "the new copy does not start: $got"
[ "$got" = "$VERSION" ] || die "the new copy reports '$got', not $VERSION; nothing was changed"
date +%s > "$STAGE/INSTALLED_AT"

mkdir -p "$APP" "$BIN_DIR"
# The release the shim runs now stays as the one rollback copy (`ultraterm-computer-use update --rollback`).
# Matched by folder name (unique per install): the updater may reach this folder through another path.
PREV=""
for d in "$APP"/release-*; do
  [ -d "$d" ] && grep -qF "/${d##*/}/" "$SHIM" 2>/dev/null && PREV=$d
done
# Each install gets its own folder, so re-running the same version never removes the live release.
REL=$(mktemp -d "$APP/release-$VERSION-XXXXXX") || die "cannot create a release folder under $APP"
rmdir "$REL" && mv "$STAGE" "$REL" || die "cannot move the new release into $APP"
printf '#!/bin/sh\n# UTCU_SHIM\nexec "%s" "$@"\n' "$REL/bin/ultraterm-computer-use" > "$SHIM.tmp.$$"
chmod 755 "$SHIM.tmp.$$"
mv -f "$SHIM.tmp.$$" "$SHIM"

# Keep the release the shim points at and the one it replaced; nothing older. The downloaded Node of
# earlier installs is no longer used.
for d in "$APP"/release-* "$APP"/.rollback-* "$APP"/*.rollback; do
  [ -d "$d" ] || continue
  [ "$d" = "$REL" ] || [ "$d" = "$PREV" ] || rm -rf "$d" || true
done
rm -rf "$HOME_DIR/runtime"

say "UltraTerm Computer Use $VERSION installed ($SHIM)."
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) say "Add $BIN_DIR to your PATH:  export PATH=\"$BIN_DIR:\$PATH\"" ;;
esac
# UTCU_INSTALL_CHECK: this check is not the first real run, so the rollback copy stays.
UTCU_INSTALL_CHECK=1 "$SHIM" doctor </dev/null || say "doctor reported a problem; run 'ultraterm-computer-use doctor' inside your desktop session."
say "Next: ultraterm-computer-use list-apps"
}

main "$@"
