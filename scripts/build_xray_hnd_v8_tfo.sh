#!/usr/bin/env bash
# Rebuild the HND ARM64 legacy TCP Fast Open core used by build.sh.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
rev=94ffd50060f1cfd5d7482ec90a23a92bdefdff68
version=v26.6.1-94ffd50
go_bin=$(command -v go)
upx_bin=$(command -v "${UPX:-upx}")
[[ $(GOTOOLCHAIN=local "$go_bin" env GOVERSION) == go1.26.3 ]] || { echo 'Go 1.26.3 is required' >&2; exit 1; }
[[ "$("$upx_bin" --version)" == 'upx 5.0.2'* ]] || { echo 'UPX 5.0.2 is required' >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
git -C "$tmp" init -q
git -C "$tmp" fetch -q --depth=1 https://github.com/XTLS/Xray-core.git "$rev"
git -C "$tmp" checkout -q --detach FETCH_HEAD
[[ $(git -C "$tmp" rev-parse HEAD) == "$rev" ]]
cd "$tmp"
git apply "$root/scripts/patches/xray-v26.6.1-msg-fastopen.patch"
export GOTOOLCHAIN=local
if [[ $("$go_bin" env GOHOSTOS) == linux ]]; then
    "$go_bin" test -run '^TestLegacyTLSFastOpen' ./transport/internet
fi
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$go_bin" build -trimpath -buildvcs=false \
    -ldflags '-s -w -buildid= -X github.com/xtls/xray-core/core.build=fancyss-tfo-94ffd50' -o "$tmp/xray" ./main
"$upx_bin" --lzma -9 -o "$tmp/xray.packed" "$tmp/xray"
"$upx_bin" -t "$tmp/xray.packed"
variant="$root/binaries/xray/hnd_v8/$version"
mkdir -p "$variant" "$root/fancyss/bin-hnd_v8"
install -m 755 "$tmp/xray.packed" "$variant/xray_arm64"
install -m 755 "$tmp/xray.packed" "$root/fancyss/bin-hnd_v8/xray"
