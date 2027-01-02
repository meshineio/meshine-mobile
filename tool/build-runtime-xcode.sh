#!/bin/sh
set -eu
# The library is built only for devices. Without it, apps that use it can't open.
[ "${PLATFORM_NAME:-}" = iphoneos ] || exit 0
case "${OTHER_LDFLAGS:-}" in
  *libmeshine_runtime.a*) ;;
  *) echo 'Run sh tool/build-runtime.sh ios before starting Xcode.' >&2; exit 1 ;;
esac
sh "$SRCROOT/../tool/build-runtime.sh" ios
