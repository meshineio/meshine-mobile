#!/bin/sh
set -eu
# Flutter encodes each --dart-define separately.
flag=$(printf %s MESHINE_RUNTIME=true | base64)
case ",${DART_DEFINES:-}," in
  *",$flag,"*) ;;
  *) exit 0 ;;
esac
case "${OTHER_LDFLAGS:-}" in
  *libmeshine_runtime.a*) ;;
  *) echo 'Run sh tool/build-runtime.sh ios before starting Xcode.' >&2; exit 1 ;;
esac
sh "$SRCROOT/../tool/build-runtime.sh" ios
