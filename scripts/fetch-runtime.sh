#!/usr/bin/env bash
# Download a prebuilt wgpu-native runtime from the z-wgpu-native release assets
# and unpack it into lib/ and include/.
#
# Assets are named z-wgpu-native-<version>-<target>.tar.gz, or .zip on Windows.
set -euo pipefail

REPO="${Z_WGPU_NATIVE_REPO:-toastyyyxd/z-wgpu-native}"
BASE_URL="${Z_WGPU_NATIVE_RELEASE_URL:-https://github.com/${REPO}/releases/download}"
API_URL="${Z_WGPU_NATIVE_API_URL:-https://api.github.com/repos/${REPO}/releases/latest}"
RELEASE="latest"
TARGET=""
DEST="lib"
INCLUDE="include"

usage() {
    cat <<'EOF'
Fetch a prebuilt wgpu-native runtime from z-wgpu-native release assets.

Usage: scripts/fetch-runtime.sh [options]

Options:
  --release <version>   Release without the leading "v" (default: latest)
                        e.g. --release 1.4.0-zig0.18-dev
  --target <target>     Release target (default: detected from this machine)
                        e.g. x86_64-linux-gnu, aarch64-linux-musl,
                             x86_64-windows-gnu, aarch64-macos
  --dest <dir>          Where libwgpu_native.* goes (default: lib)
  --include <dir>       Where the C headers go (default: include)
  --base-url <url>      Override the release download URL (testing/mirrors)
  -h, --help            Show this help

After it finishes, `zig build example-compute` and `zig build example-offscreen`
pick the library up from lib/ automatically.

Environment overrides: Z_WGPU_NATIVE_REPO, Z_WGPU_NATIVE_RELEASE_URL,
Z_WGPU_NATIVE_API_URL.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

detect_target() {
    local os arch libc
    os="$(uname -s)"
    arch="$(uname -m)"
    case "$os" in
        Linux)
            libc="gnu"
            if ldd --version 2>&1 | grep -qi musl; then libc="musl"; fi
            case "$arch" in
                x86_64|amd64) echo "x86_64-linux-$libc" ;;
                aarch64|arm64) echo "aarch64-linux-$libc" ;;
                *) die "unsupported Linux architecture: $arch" ;;
            esac
            ;;
        Darwin)
            case "$arch" in
                arm64|aarch64) echo "aarch64-macos" ;;
                *) die "only aarch64 macOS builds are published (got $arch)" ;;
            esac
            ;;
        MINGW*|MSYS*|CYGWIN*)
            case "$arch" in
                x86_64|amd64) echo "x86_64-windows-gnu" ;;
                aarch64|arm64) echo "aarch64-windows-gnu" ;;
                *) die "unsupported Windows architecture: $arch" ;;
            esac
            ;;
        *)
            die "unsupported operating system: $os (pass --target explicitly)"
            ;;
    esac
}

while [ $# -gt 0 ]; do
    case "$1" in
        --release) RELEASE="${2:?--release needs a value}"; shift 2 ;;
        --release=*) RELEASE="${1#*=}"; shift ;;
        --target) TARGET="${2:?--target needs a value}"; shift 2 ;;
        --target=*) TARGET="${1#*=}"; shift ;;
        --dest) DEST="${2:?--dest needs a value}"; shift 2 ;;
        --dest=*) DEST="${1#*=}"; shift ;;
        --include) INCLUDE="${2:?--include needs a value}"; shift 2 ;;
        --include=*) INCLUDE="${1#*=}"; shift ;;
        --base-url) BASE_URL="${2:?--base-url needs a value}"; shift 2 ;;
        --base-url=*) BASE_URL="${1#*=}"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

need curl
need tar
if command -v sha256sum >/dev/null 2>&1; then
    SHA256=(sha256sum -c -)
elif command -v shasum >/dev/null 2>&1; then
    SHA256=(shasum -a 256 -c -)
else
    die "required command not found: sha256sum or shasum"
fi

if [ -z "$TARGET" ]; then
    TARGET="$(detect_target)"
fi

if [ "$RELEASE" = "latest" ]; then
    latest_json="$(curl -fsSL "$API_URL")" || die "could not query $API_URL"
    RELEASE="$(printf '%s' "$latest_json" | sed -n 's/.*"tag_name":[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1)"
    [ -n "$RELEASE" ] || die "could not determine the latest release tag"
fi
RELEASE="${RELEASE#v}"
TAG="v${RELEASE}"

case "$TARGET" in
    *windows*) ASSET_EXT="zip" ;;
    *) ASSET_EXT="tar.gz" ;;
esac
if [ "$ASSET_EXT" = "zip" ]; then
    need unzip
fi

ASSET="z-wgpu-native-${RELEASE}-${TARGET}.${ASSET_EXT}"
ASSET_URL="${BASE_URL}/${TAG}/${ASSET}"
SUMS_URL="${BASE_URL}/${TAG}/SHA256SUMS"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "release: $TAG"
echo "target:  $TARGET"
echo "asset:   $ASSET"

curl -fsSL -o "$tmp/$ASSET" "$ASSET_URL" || die "could not download $ASSET_URL"
curl -fsSL -o "$tmp/SHA256SUMS" "$SUMS_URL" || die "could not download $SUMS_URL"

sums_line="$(grep -E "(^|[[:space:]])\.?/?${ASSET}\$" "$tmp/SHA256SUMS" | head -n 1 || true)"
[ -n "$sums_line" ] || die "no checksum for $ASSET in SHA256SUMS"
( cd "$tmp" && printf '%s\n' "$sums_line" | "${SHA256[@]}" )

mkdir -p "$tmp/extract"
if [ "$ASSET_EXT" = "zip" ]; then
    unzip -q "$tmp/$ASSET" -d "$tmp/extract"
else
    tar -xzf "$tmp/$ASSET" -C "$tmp/extract"
fi
[ -d "$tmp/extract/lib" ] || die "release archive has no lib/ directory"

mkdir -p "$DEST"
cp -f "$tmp"/extract/lib/libwgpu_native.* "$DEST"/ 2>/dev/null || true
cp -f "$tmp"/extract/lib/wgpu_native.* "$DEST"/ 2>/dev/null || true
[ -n "$(find "$DEST" -maxdepth 1 -name 'libwgpu_native.*' -o -maxdepth 1 -name 'wgpu_native.*' | head -n 1)" ] ||
    die "release archive contained no runtime library"

mkdir -p "$INCLUDE"
if [ -d "$tmp/extract/include" ]; then
    cp -f "$tmp"/extract/include/* "$INCLUDE"/ 2>/dev/null || true
fi

echo
echo "runtime installed in $DEST/ (headers in $INCLUDE/)"
echo "next: zig build example-compute"
echo "  or: zig build example-offscreen"
echo "  or: pass -Dwgpu=$DEST/$(basename "$(find "$DEST" -maxdepth 1 -name 'libwgpu_native.*' -o -maxdepth 1 -name 'wgpu_native.*' | head -n 1)") to your build"
