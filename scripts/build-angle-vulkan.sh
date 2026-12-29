#!/usr/bin/env bash
# Build Android arm64-v8a ANGLE Vulkan backend (libEGL_angle.so, libGLESv2_angle.so).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-${RUNNER_TEMP:-$PWD/.build}/angle-work}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist}"

mkdir -p "$WORK_DIR" "$DIST_DIR"

echo "=== Installing depot_tools ==="
DEPOT_TOOLS="$WORK_DIR/depot_tools"
if [ ! -d "$DEPOT_TOOLS" ]; then
    git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git "$DEPOT_TOOLS"
fi
export PATH="$DEPOT_TOOLS:$PATH"
"$DEPOT_TOOLS/ensure_bootstrap"
export DEPOT_TOOLS_UPDATE=0

echo "=== Syncing ANGLE (Android) ==="
cd "$WORK_DIR"
gclient config --name angle --unmanaged https://chromium.googlesource.com/angle/angle.git
if ! grep -q "target_os" .gclient; then
    echo "target_os = ['android']" >> .gclient
fi
gclient sync --no-history --shallow -D --force

ANGLE_DIR="$WORK_DIR/angle"
ANGLE_COMMIT="$(git -C "$ANGLE_DIR" rev-parse --short=12 HEAD)"
ANGLE_DATE="$(git -C "$ANGLE_DIR" show -s --format=%cs HEAD)"
ANGLE_VERSION="${ANGLE_DATE//-/}.${ANGLE_COMMIT:0:7}"
echo "ANGLE source: $ANGLE_VERSION ($ANGLE_COMMIT)"

echo "=== Applying patches/angle/patch-angle.py ==="
python3 "$REPO_ROOT/patches/angle/patch-angle.py" "$ANGLE_DIR"

cd "$ANGLE_DIR"
OUT_DIR="out/Android-arm64"
mkdir -p "$OUT_DIR"
cat > "$OUT_DIR/args.gn" <<'EOF'
target_os = "android"
target_cpu = "arm64"
is_debug = false
is_component_build = false
use_custom_libcxx = true
symbol_level = 0
arm_control_flow_integrity = "none"
android_ndk_api_level = 26
angle_enable_vulkan = true
angle_enable_gl = false
angle_enable_null = false
angle_enable_trace = false
angle_enable_swiftshader = false
angle_enable_vulkan_validation_layers = false
angle_enable_vulkan_api_dump_layer = false
angle_build_tests = false
build_angle_deqp_tests = false
angle_assert_always_on = false
angle_expose_non_conformant_extensions_and_versions = true
EOF

echo "=== Generating build files and compiling libEGL + libGLESv2 ==="
gn gen "$OUT_DIR"
autoninja -C "$OUT_DIR" libEGL libGLESv2

# Locate bundled llvm-strip / llvm-readelf
LLVM_BIN="$ANGLE_DIR/third_party/llvm-build/Release+Asserts/bin"
if [ -x "$LLVM_BIN/llvm-strip" ]; then
    LLVM_STRIP="$LLVM_BIN/llvm-strip"
else
    LLVM_STRIP="$(find "$ANGLE_DIR/third_party" -name llvm-strip -type f -executable 2>/dev/null | head -n1 || command -v llvm-strip)"
fi
if [ -x "$LLVM_BIN/llvm-readelf" ]; then
    LLVM_READELF="$LLVM_BIN/llvm-readelf"
else
    LLVM_READELF="$(find "$ANGLE_DIR/third_party" -name llvm-readelf -type f -executable 2>/dev/null | head -n1 || command -v readelf)"
fi

echo "Using strip: $LLVM_STRIP"
echo "Using readelf: $LLVM_READELF"

STAGE="$WORK_DIR/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"

for name in libGLESv2_angle.so libEGL_angle.so; do
    if [ -f "$OUT_DIR/$name" ]; then
        cp -L "$OUT_DIR/$name" "$STAGE/$name"
    else
        echo "Missing expected ANGLE output: $OUT_DIR/$name" >&2
        ls -la "$OUT_DIR"/*.so* >&2 || true
        exit 1
    fi
    patchelf --remove-rpath "$STAGE/$name" 2>/dev/null || true
    patchelf --set-soname "$name" "$STAGE/$name"
    "$LLVM_STRIP" --strip-unneeded "$STAGE/$name"
done

echo "=== Running ELF audit ==="
READELF="$LLVM_READELF" "$REPO_ROOT/scripts/audit-elf.sh" \
    "$STAGE/libGLESv2_angle.so" \
    "$STAGE/libEGL_angle.so"

echo "=== Packaging dist/angle-vulkan-arm64-v8a.zip ==="
export STAGE ANGLE_VERSION ANGLE_COMMIT DIST_DIR
python3 - <<'PYEOF'
import json, os, pathlib

stage = pathlib.Path(os.environ["STAGE"])
meta = {
    "schemaVersion": 1,
    "name": "angle-vulkan",
    "abi": "arm64-v8a",
    "minApi": 26,
    "version": os.environ["ANGLE_VERSION"],
    "commit": os.environ["ANGLE_COMMIT"],
    "libraries": [
        "libGLESv2_angle.so",
        "libEGL_angle.so",
    ],
}
(stage / "meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")

buildinfo = {
    "addon": "angle-vulkan",
    "filename": "angle-vulkan-arm64-v8a.zip",
    "version": os.environ["ANGLE_VERSION"],
    "commit": os.environ["ANGLE_COMMIT"],
    "abi": "arm64-v8a",
    "contents": meta["libraries"] + ["meta.json"],
}
pathlib.Path(os.environ["DIST_DIR"], "angle-vulkan.buildinfo.json").write_text(
    json.dumps(buildinfo, indent=2) + "\n", encoding="utf-8"
)
PYEOF

rm -f "$DIST_DIR/angle-vulkan-arm64-v8a.zip"
(cd "$STAGE" && zip -9 "$DIST_DIR/angle-vulkan-arm64-v8a.zip" \
    libGLESv2_angle.so libEGL_angle.so meta.json)

ls -lh "$DIST_DIR/angle-vulkan-arm64-v8a.zip"
echo "Done: angle-vulkan-arm64-v8a.zip"
