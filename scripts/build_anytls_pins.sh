#!/usr/bin/env bash
# Rebuild the fork's pinned AnyTLS client, subscription parser and node tools on Linux.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
zig_bin=$(command -v "${ZIG:-zig}")
if [[ "$("$zig_bin" version)" != 0.15.2 ]]; then
    echo 'This release uses Zig 0.15.2.' >&2
    exit 1
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export ZIG="$zig_bin" GLOBAL_CACHE_DIR="$scratch/zig-global"
export FANCYSS_BINARIES_ROOT="$scratch/binaries"

for tool in anytls-zig sub-tool node-tool; do
    source_dir="$root/tool/$tool"
    commit=$(git -C "$root" rev-parse "HEAD:tool/$tool")
    git -C "$source_dir" cat-file -e "$commit^{commit}" || {
        echo "Initialize the pinned tool/$tool submodule before rebuilding." >&2
        exit 1
    }
    mkdir "$scratch/$tool"
    git -C "$source_dir" archive "$commit" | tar -x -C "$scratch/$tool"
    case "$tool" in
        anytls-zig) patch_file=anytls-zig-cert-pin.patch ;;
        *) patch_file="$tool-anytls-cert-pin.patch" ;;
    esac
    (
        cd "$scratch/$tool"
        git apply "$root/scripts/patches/$patch_file"
        bash scripts/build-release.sh --no-upx
    )
    (cd "$FANCYSS_BINARIES_ROOT/$tool" && sha256sum -c SHA256SUMS-v*)
done
for tool in anytls-zig sub-tool node-tool; do
    mkdir -p "$root/binaries/$tool"
    cp -p "$FANCYSS_BINARIES_ROOT/$tool/"* "$root/binaries/$tool/"
done
