#!/usr/bin/env bash
# Builds the Go core as FlClashCore.xcframework for the iOS app and its packet
# tunnel extension. Needs macOS with Xcode and Go on PATH.
#
#   ios/scripts/build_core.sh [output-dir]
#
# The same flags the Android gomobile build uses (see android/core), minus the
# cmfa tag: mihomo's cmfa code paths are Android-only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_DIR="${1:-$ROOT/ios/Frameworks}"
CORE_DIR="$ROOT/core"
CONFIG="$ROOT/build_config.yaml"

config_value() {
  sed -n "s/^$1:[[:space:]]*\"\{0,1\}\([^\"]*\)\"\{0,1\}[[:space:]]*$/\1/p" "$CONFIG" | head -n 1
}

TAGS="$(config_value ios_tags)"
[ -n "$TAGS" ] || TAGS="$(config_value tags)"
LDFLAGS="$(config_value go_ldflags)"
VERSION="$(config_value core_version)"
IOS_VERSION="${IOS_DEPLOYMENT_TARGET:-15.0}"

TOOLS="$(mktemp -d)"
trap 'rm -rf "$TOOLS"' EXIT

cd "$CORE_DIR"
go build -o "$TOOLS/" golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
export PATH="$TOOLS:$PATH"

# gomobile links the library as the main package of a module it generates, so
# the GODEBUG defaults core/go.mod sets have to be passed on explicitly.
GODEBUG_DEFAULT="$(go list -f '{{.DefaultGODEBUG}}' ./cmd/core)"
if [ -n "$VERSION" ]; then
  LDFLAGS="$LDFLAGS -X=github.com/metacubex/mihomo/constant.Version=$VERSION"
fi
LDFLAGS="$LDFLAGS -X=runtime.godebugDefault=$GODEBUG_DEFAULT"

mkdir -p "$OUT_DIR"
rm -rf "$OUT_DIR/FlClashCore.xcframework"

echo "gomobile bind: tags=$TAGS iosversion=$IOS_VERSION"
# Device slice only: a NetworkExtension does not run in the simulator.
gomobile bind \
  -target=ios/arm64 \
  -iosversion="$IOS_VERSION" \
  -tags="$TAGS" \
  -ldflags="$LDFLAGS" \
  -trimpath \
  -o "$OUT_DIR/FlClashCore.xcframework" \
  ./mobile

echo "Built $OUT_DIR/FlClashCore.xcframework"
