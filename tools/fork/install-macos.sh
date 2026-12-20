#!/bin/bash
# Install a fork build on macOS. Run this on the Mac, not on the build server.
#
# Usage: install-macos.sh [tarball] [install-dir]
#   e.g. install-macos.sh firefox-153.0.1.en-US.mac-aarch64.tar.gz
#   or:  install-macos.sh firefox-153.0.1.en-US.mac-x86_64.tar.gz
#
# Installs under ~/Applications rather than /Applications. The updater runs as
# the invoking user and elevates only when the install directory is not
# writable by it (toolkit/xre/nsUpdateDriver.cpp:451); an install under
# /Applications owned by anyone else would therefore prompt for an
# administrator password on every single update. Elevation on macOS also goes
# through a privileged helper that checks the caller against a code signing
# requirement, which an unsigned fork build cannot satisfy.
#
# These builds carry no Developer ID signature and are not notarized. The
# individual binaries are ad-hoc signed by the linker, which is what Apple
# Silicon requires to execute them at all, but the bundle as a whole is
# unsigned, so Gatekeeper blocks it while the quarantine flag is set. This
# script clears that flag, which is the same thing `xattr -dr` does by hand.

set -euo pipefail

trap 'echo "ERROR: install-macos.sh line $LINENO failed: $BASH_COMMAND" >&2' ERR

TARBALL="${1:-}"
PREFIX="${2:-$HOME/Applications}"

if [ -z "$TARBALL" ]; then
  echo "usage: install-macos.sh <tarball> [install-dir]" >&2
  echo "  e.g. install-macos.sh firefox-153.0.1.en-US.mac-aarch64.tar.gz" >&2
  exit 1
fi

if [ ! -f "$TARBALL" ]; then
  echo "ERROR: $TARBALL not found." >&2
  exit 1
fi

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: this installs a macOS build; run it on the Mac." >&2
  exit 1
fi

# Each tarball is single-architecture, not a universal binary, and the archive
# name carries which one (MOZ_PKG_PLATFORM: mac-aarch64 or mac-x86_64). Rosetta
# translates x86_64 to arm64, never the other way round, so an arm64 Mac can
# run either, but an Intel Mac can only run the x86_64 one.
case "$TARBALL" in
  *.mac-aarch64.*) required_arch=arm64 ;;
  *.mac-x86_64.*)  required_arch=x86_64 ;;
  *)
    echo "ERROR: $TARBALL does not look like a mac-aarch64 or mac-x86_64 build." >&2
    exit 1
    ;;
esac

host_arch="$(uname -m)"
if [ "$required_arch" = "arm64" ] && [ "$host_arch" != "arm64" ]; then
  echo "ERROR: $TARBALL is for Apple Silicon, and this Mac is $host_arch." >&2
  echo "Rosetta only translates x86_64 to arm64, never the other way round," >&2
  echo "so there is nothing this Mac can do with it. Get the mac-x86_64 build" >&2
  echo "instead." >&2
  exit 1
fi

mkdir -p "$PREFIX"
if [ ! -w "$PREFIX" ]; then
  echo "ERROR: $PREFIX is not writable by $(id -un)." >&2
  echo "Choose a location you own, or every update will ask for a password." >&2
  exit 1
fi

# Unpacked next to the destination rather than in /tmp: /tmp is often a
# different filesystem, which would turn the move below into a slow copy.
STAGING="$(mktemp -d "$PREFIX/.firefox-fork-install.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

echo "Unpacking $TARBALL"
# The archive holds a single top-level directory containing the bundle. That
# directory and the bundle itself are both named after MOZ_PKG_APPNAME
# (MOZ_APP_BASENAME lowercased/titlecased), not hardcoded "firefox" -- this
# fork overrides it, so the archive now holds foxy/Foxy.app rather than
# firefox/Nightly.app.
tar -xf "$TARBALL" -C "$STAGING"

shopt -s nullglob
BUNDLES=("$STAGING"/*/*.app)
shopt -u nullglob
if [ "${#BUNDLES[@]}" -ne 1 ]; then
  echo "ERROR: expected one .app in the archive, found ${#BUNDLES[@]}." >&2
  exit 1
fi

APP_NAME="$(basename "${BUNDLES[0]}")"
INSTALL_DIR="$PREFIX/$APP_NAME"

if [ -d "$INSTALL_DIR" ]; then
  echo "Removing the previous install at $INSTALL_DIR"
  # A replace rather than a merge. Leaving the old bundle in place would keep
  # files this release has dropped, and the updater's own bookkeeping assumes
  # the bundle matches the manifest it was packaged from.
  rm -rf "$INSTALL_DIR"
fi

mv "${BUNDLES[0]}" "$INSTALL_DIR"

# Downloading through a browser marks the archive, and everything unpacked from
# it, with com.apple.quarantine. Launching a quarantined bundle that carries no
# Developer ID signature gets refused outright, usually reported as the
# application being damaged.
if command -v xattr >/dev/null 2>&1; then
  xattr -dr com.apple.quarantine "$INSTALL_DIR" 2>/dev/null || true
fi

# Registering the bundle means Finder and `open -a` find it immediately rather
# than whenever Launch Services next rescans.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "$INSTALL_DIR" >/dev/null 2>&1 || true
fi

echo
echo "Installed to $INSTALL_DIR"
echo
echo "Run it with: open '$INSTALL_DIR'"
echo
echo "To load an unsigned extension, set xpinstall.signatures.required to false"
echo "in about:config. Check for updates under About; the build points at the"
echo "fork update server and applies them in place."
echo
echo "Also confirm browser.download.force_save_internally_handled_attachments"
echo "is false. It defaults to false, but a profile that has it on saves a PDF"
echo "served as an attachment straight to disk without going through the"
echo "helper-app dialog, and the extension never sees onDeterminingFilename"
echo "for it. Both are profile settings: set them once, not after every update."
