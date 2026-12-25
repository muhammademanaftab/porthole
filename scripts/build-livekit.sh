#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=v1.14.1
COMMIT=8a74bad9688b94282ffb8f511a1f6645738886d1
MIN_GO=1.27.5
MIN_MACOS=14.0
SRC="$PWD/.build/livekit/src"
OUT="$PWD/.build/livekit/livekit-server"
LICENCES="$PWD/.build/livekit/livekit-server-licences.txt"
if ! command -v go >/dev/null; then echo "go not found: brew install go" >&2; exit 1; fi
GO=$(go env GOVERSION)
if [ "$(printf '%s\n%s\n' "$MIN_GO" "${GO#go}" | sort -V | head -1)" != "$MIN_GO" ]; then
  echo "$GO is too old: livekit-server needs Go $MIN_GO or later, which has the current security fixes" >&2
  exit 1
fi
rm -rf "$SRC" "$OUT" "$LICENCES"
git clone --quiet --depth 1 --branch "$VERSION" https://github.com/livekit/livekit.git "$SRC" >&2
if [ "$(git -C "$SRC" rev-parse HEAD)" != "$COMMIT" ]; then
  echo "livekit $VERSION is no longer commit $COMMIT; not building it" >&2
  exit 1
fi
export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS
export CGO_ENABLED=1 GOOS=darwin GOARCH=arm64
export CGO_CFLAGS="-mmacosx-version-min=$MIN_MACOS" CGO_LDFLAGS="-mmacosx-version-min=$MIN_MACOS"
(cd "$SRC" && go build -trimpath -ldflags "-s -w" -o "$OUT" ./cmd/server) >&2

licences() {
  local name=$1 file found=0
  shift
  while IFS= read -r file; do
    found=1
    printf '=== %s: %s\n\n' "$name" "$(basename "$file")"
    cat "$file"
    printf '\n\n'
  done < <(find "$@" -name testdata -prune -o -type f \( -iname 'licen[cs]e*' -o -iname 'copying*' -o -iname 'notice*' -o -iname 'patents*' \) -print | sort)
  if [ "$found" = 0 ]; then echo "no licence text found for $name" >&2; return 1; fi
}

modules=$(go version -m "$OUT" | awk '$1 == "dep" { print $2 }')
{
  licences "livekit-server $VERSION" "$SRC"
  licences "Go $GO" "$(go env GOROOT)" -maxdepth 1
  (cd "$SRC" && go list -m -f '{{.Path}} {{.Version}}|{{.Dir}}' $modules) | while IFS='|' read -r name dir; do
    licences "$name" "$dir"
  done
} > "$LICENCES"
echo "$OUT"
