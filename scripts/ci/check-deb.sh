#!/bin/bash
# Checks that a built .deb holds an app that can start and be launched.
#
# Usage: scripts/ci/check-deb.sh PACKAGE.deb VERSION
set -euo pipefail

DEB="$(realpath "$1")"
VERSION="$2"
cd "$(dirname "$0")/../.."
APP_ID="$(sed -n 's/^set(APPLICATION_ID "\([^"]*\)").*/\1/p' linux/CMakeLists.txt)"

fail() {
  echo "::error::$(basename "$DEB"): $1"
  exit 1
}

dpkg-deb --info "$DEB"
[ "$(dpkg-deb --field "$DEB" Version)" = "$VERSION" ] || fail "version is not $VERSION"

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
dpkg-deb --extract "$DEB" "$ROOT"

DESKTOP="usr/share/applications/${APP_ID}.desktop"
for path in \
  opt/gitopen/gitopen \
  opt/gitopen/lib/libapp.so \
  opt/gitopen/lib/libflutter_linux_gtk.so \
  opt/gitopen/data/icudtl.dat \
  usr/bin/gitopen \
  usr/share/icons/hicolor/256x256/apps/gitopen.png \
  "$DESKTOP"; do
  [ -s "$ROOT/$path" ] || fail "missing $path"
done
[ -d "$ROOT/opt/gitopen/data/flutter_assets" ] || fail "missing flutter_assets"
[ -x "$ROOT/opt/gitopen/gitopen" ] || fail "the app is not executable"
[ -x "$ROOT/usr/bin/gitopen" ] || fail "the launcher is not executable"
grep -qx "StartupWMClass=${APP_ID}" "$ROOT/$DESKTOP" || fail "StartupWMClass is not $APP_ID"

missing="$(ldd "$ROOT/opt/gitopen/gitopen" | grep 'not found' || true)"
[ -z "$missing" ] || fail "unresolved libraries: $missing"

echo "Package OK: $(basename "$DEB")"
