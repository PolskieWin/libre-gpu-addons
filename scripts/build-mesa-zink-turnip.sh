#!/usr/bin/env bash
# Build Android arm64-v8a Mesa split package:
#   - Build A: artdeell/mesa-unified (mojo/26.1-v2) -> libdrm.so, libgallium_dri.so, libEGL_mesa.so
#   - Build B: upstream mesa/mesa (main) -> standalone libvulkan_freedreno.so (Turnip, zero libdrm)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-${RUNNER_TEMP:-$PWD/.build}/mesa-work}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist}"
NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK:-}}"

if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
    echo "ANDROID_NDK_HOME must point to an installed Android NDK r29 directory." >&2
    exit 1
fi

TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
LLVM_STRIP="$TOOLCHAIN/bin/llvm-strip"
LLVM_READELF="$TOOLCHAIN/bin/llvm-readelf"
CC_BIN="$TOOLCHAIN/bin/aarch64-linux-android29-clang"
CXX_BIN="$TOOLCHAIN/bin/aarch64-linux-android29-clang++"
AR_BIN="$TOOLCHAIN/bin/llvm-ar"

for bin in "$CC_BIN" "$CXX_BIN" "$AR_BIN" "$LLVM_STRIP" "$LLVM_READELF" patchelf meson ninja python3 zip; do
    if ! command -v "$bin" >/dev/null 2>&1 && [ ! -x "$bin" ]; then
        echo "Missing required tool: $bin" >&2
        exit 1
    fi
done

mkdir -p "$WORK_DIR" "$DIST_DIR"
CROSS_FILE="$WORK_DIR/android-arm64.cross"

cat > "$CROSS_FILE" <<EOF
[binaries]
c = '$CC_BIN'
cpp = '$CXX_BIN'
ar = '$AR_BIN'
strip = '$LLVM_STRIP'
pkgconfig = 'pkg-config'

[built-in options]
c_args = ['-O3', '-fPIC']
cpp_args = ['-O3', '-fPIC']
cpp_link_args = ['-static-libstdc++']

[properties]
needs_exe_wrapper = true
pkg_config_libdir = '/nonexistent'

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
EOF

# Configure ccache if available
if command -v ccache >/dev/null 2>&1; then
    export CC_WRAPPER="ccache"
    cat > "$CROSS_FILE" <<EOF
[binaries]
c = ['ccache', '$CC_BIN']
cpp = ['ccache', '$CXX_BIN']
ar = '$AR_BIN'
strip = '$LLVM_STRIP'
pkgconfig = 'pkg-config'

[built-in options]
c_args = ['-O3', '-fPIC']
cpp_args = ['-O3', '-fPIC']
cpp_link_args = ['-static-libstdc++']

[properties]
needs_exe_wrapper = true
pkg_config_libdir = '/nonexistent'

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
EOF
fi

echo "=== [Build A] Cloning artdeell/mesa-unified (mojo/26.1-v2) ==="
UNIFIED_SRC="$WORK_DIR/mesa-unified"
UNIFIED_BUILD="$WORK_DIR/build-gallium"
rm -rf "$UNIFIED_SRC" "$UNIFIED_BUILD"
git clone --depth 1 --branch mojo/26.1-v2 https://github.com/artdeell/mesa-unified.git "$UNIFIED_SRC"
GALLIUM_COMMIT="$(git -C "$UNIFIED_SRC" rev-parse --short=12 HEAD)"
GALLIUM_VERSION="$(tr -d '[:space:]' < "$UNIFIED_SRC/VERSION")"
echo "Gallium source: $GALLIUM_VERSION ($GALLIUM_COMMIT)"

python3 "$REPO_ROOT/patches/mesa/fix-android-shims.py" "$UNIFIED_SRC"

echo "=== [Build A] Configuring Gallium Zink + Freedreno KGSL + EGL + libdrm ==="
meson setup "$UNIFIED_BUILD" "$UNIFIED_SRC" \
    --cross-file="$CROSS_FILE" \
    -Dbuildtype=release \
    -Dplatforms=android \
    -Dplatform-sdk-version=29 \
    -Dandroid-stub=true \
    -Dandroid-libbacktrace=disabled \
    -Degl=enabled \
    -Degl-lib-suffix=_mesa \
    -Dgles1=disabled \
    -Dgles2=enabled \
    -Dgles-lib-suffix=_mesa \
    -Dglx=disabled \
    -Dgbm=disabled \
    -Dllvm=disabled \
    -Dshared-llvm=disabled \
    -Dvalgrind=disabled \
    -Dlibunwind=disabled \
    -Dgallium-drivers=freedreno,zink \
    -Dvulkan-drivers= \
    -Dfreedreno-kmds=kgsl \
    -Dallow-fallback-for=libdrm \
    -Dlibdrm:intel=disabled \
    -Dlibdrm:radeon=disabled \
    -Dlibdrm:amdgpu=disabled \
    -Dlibdrm:nouveau=disabled \
    -Dlibdrm:vmwgfx=disabled \
    -Dlibdrm:omap=disabled \
    -Dlibdrm:exynos=disabled \
    -Dlibdrm:freedreno=disabled \
    -Dlibdrm:tegra=disabled \
    -Dlibdrm:vc4=disabled \
    -Dlibdrm:etnaviv=disabled \
    -Dlibdrm:cairo-tests=disabled \
    -Dlibdrm:man-pages=disabled \
    -Dlibdrm:valgrind=disabled \
    -Dlibdrm:freedreno-kgsl=false \
    -Dlibdrm:install-test-programs=false \
    -Dlibdrm:udev=false \
    -Dlibdrm:tests=false \
    -Dstrip=true

echo "=== [Build A] Compiling ==="
ninja -C "$UNIFIED_BUILD"

echo "=== [Build B] Cloning upstream mesa/mesa (main) ==="
TURNIP_SRC="$WORK_DIR/mesa-turnip"
TURNIP_BUILD="$WORK_DIR/build-turnip"
rm -rf "$TURNIP_SRC" "$TURNIP_BUILD"
git clone --depth 1 --branch main https://gitlab.freedesktop.org/mesa/mesa.git "$TURNIP_SRC"
TURNIP_COMMIT="$(git -C "$TURNIP_SRC" rev-parse --short=12 HEAD)"
TURNIP_VERSION="$(tr -d '[:space:]' < "$TURNIP_SRC/VERSION")"
echo "Turnip source: $TURNIP_VERSION ($TURNIP_COMMIT)"

python3 "$REPO_ROOT/patches/mesa/fix-android-shims.py" "$TURNIP_SRC"
python3 "$REPO_ROOT/patches/mesa/mr46551_vpc_typos.py" "$TURNIP_SRC"

echo "=== [Build B] Configuring standalone Turnip ICD (zero libdrm) ==="
meson setup "$TURNIP_BUILD" "$TURNIP_SRC" \
    --cross-file="$CROSS_FILE" \
    -Dbuildtype=release \
    -Dplatforms=android \
    -Dplatform-sdk-version=29 \
    -Dandroid-stub=true \
    -Dandroid-libbacktrace=disabled \
    -Degl=disabled \
    -Dgles1=disabled \
    -Dgles2=disabled \
    -Dopengl=false \
    -Dglx=disabled \
    -Dgbm=disabled \
    -Dllvm=disabled \
    -Dshared-llvm=disabled \
    -Dvalgrind=disabled \
    -Dlibunwind=disabled \
    -Dgallium-drivers= \
    -Dvulkan-drivers=freedreno \
    -Dvulkan-beta=true \
    -Dfreedreno-kmds=kgsl \
    -Db_lto=true \
    -Dallow-broken-lto=true \
    -Dstrip=true

echo "=== [Build B] Compiling ==="
ninja -C "$TURNIP_BUILD"

echo "=== Staging & normalizing SONAMEs / DT_NEEDED ==="
STAGE="$WORK_DIR/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE"

find_so() {
    local dir="$1"
    local pattern="$2"
    local found
    found="$(find "$dir" -type f -name "$pattern" | head -n1)"
    if [ -z "$found" ]; then
        echo "Could not find '$pattern' in $dir" >&2
        echo "Available .so files:" >&2
        find "$dir" -name '*.so*' >&2
        exit 1
    fi
    echo "$found"
}

LIBDRM_SRC="$(find "$UNIFIED_BUILD/subprojects" -maxdepth 3 -type f \( -name "libdrm.so" -o -name "libdrm.so.*" \) | head -n1)"
if [ -z "$LIBDRM_SRC" ]; then
    echo "Could not find libdrm.so in $UNIFIED_BUILD/subprojects" >&2
    find "$UNIFIED_BUILD" -name 'libdrm*.so*' >&2
    exit 1
fi
GALLIUM_SRC="$(find "$UNIFIED_BUILD/src/gallium" -type f \( -name "libgallium_dri.so" -o -name "libgallium-*.so" \) | head -n1)"
if [ -z "$GALLIUM_SRC" ]; then
    echo "Could not find libgallium_dri.so / libgallium-*.so in $UNIFIED_BUILD/src/gallium" >&2
    find "$UNIFIED_BUILD" -name '*.so*' >&2
    exit 1
fi
EGL_SRC="$(find_so "$UNIFIED_BUILD/src/egl" "libEGL_mesa.so")"
TURNIP_SRC_SO="$(find_so "$TURNIP_BUILD/src/freedreno/vulkan" "libvulkan_freedreno.so")"

GALLIUM_ORIG_NAME="$(basename "$GALLIUM_SRC")"
LIBDRM_ORIG_NAME="$(basename "$LIBDRM_SRC")"

cp -L "$LIBDRM_SRC" "$STAGE/libdrm.so"
cp -L "$GALLIUM_SRC" "$STAGE/libgallium_dri.so"
cp -L "$EGL_SRC" "$STAGE/libEGL_mesa.so"
cp -L "$TURNIP_SRC_SO" "$STAGE/libvulkan_freedreno.so"

for lib in libdrm.so libgallium_dri.so libEGL_mesa.so libvulkan_freedreno.so; do
    path="$STAGE/$lib"
    patchelf --remove-rpath "$path" 2>/dev/null || true
    patchelf --set-soname "$lib" "$path"

    # Replace any versioned libdrm or libgallium DT_NEEDED references
    while IFS= read -r needed; do
        case "$needed" in
            libdrm.so.*)
                echo "  [$lib] replace-needed $needed -> libdrm.so"
                patchelf --replace-needed "$needed" libdrm.so "$path"
                ;;
            libgallium-*.so)
                echo "  [$lib] replace-needed $needed -> libgallium_dri.so"
                patchelf --replace-needed "$needed" libgallium_dri.so "$path"
                ;;
        esac
    done < <("$LLVM_READELF" -d "$path" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\].*/\1/p')

    "$LLVM_STRIP" --strip-unneeded "$path"
done

echo "=== Running ELF audit ==="
READELF="$LLVM_READELF" "$REPO_ROOT/scripts/audit-elf.sh" \
    "$STAGE/libdrm.so" \
    "$STAGE/libgallium_dri.so" \
    "$STAGE/libEGL_mesa.so" \
    "$STAGE/libvulkan_freedreno.so"

# Double-check Turnip has zero libdrm dependency
if "$LLVM_READELF" -d "$STAGE/libvulkan_freedreno.so" | grep -q 'libdrm'; then
    echo "[FAIL] Standalone libvulkan_freedreno.so unexpectedly references libdrm!" >&2
    exit 1
fi

echo "=== Packaging dist/mesa-zink-turnip-arm64-v8a.zip ==="
export STAGE GALLIUM_VERSION GALLIUM_COMMIT TURNIP_VERSION TURNIP_COMMIT DIST_DIR
python3 - <<'PYEOF'
import json, os, pathlib

stage = pathlib.Path(os.environ["STAGE"])
meta = {
    "schemaVersion": 1,
    "name": "mesa-zink-turnip",
    "abi": "arm64-v8a",
    "minApi": 29,
    "galliumVersion": os.environ["GALLIUM_VERSION"],
    "galliumCommit": os.environ["GALLIUM_COMMIT"],
    "turnipVersion": os.environ["TURNIP_VERSION"],
    "turnipCommit": os.environ["TURNIP_COMMIT"],
    "libraryName": "libvulkan_freedreno.so",
    "libraries": [
        "libdrm.so",
        "libgallium_dri.so",
        "libEGL_mesa.so",
        "libvulkan_freedreno.so",
    ],
}
(stage / "meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")

buildinfo = {
    "addon": "mesa-zink-turnip",
    "filename": "mesa-zink-turnip-arm64-v8a.zip",
    "version": f"gallium-{os.environ['GALLIUM_VERSION']}+turnip-{os.environ['TURNIP_VERSION']}",
    "commit": f"{os.environ['GALLIUM_COMMIT']}+{os.environ['TURNIP_COMMIT']}",
    "abi": "arm64-v8a",
    "contents": meta["libraries"] + ["meta.json"],
}
pathlib.Path(os.environ["DIST_DIR"], "mesa-zink-turnip.buildinfo.json").write_text(
    json.dumps(buildinfo, indent=2) + "\n", encoding="utf-8"
)
PYEOF

rm -f "$DIST_DIR/mesa-zink-turnip-arm64-v8a.zip"
(cd "$STAGE" && zip -9 "$DIST_DIR/mesa-zink-turnip-arm64-v8a.zip" \
    libdrm.so libgallium_dri.so libEGL_mesa.so libvulkan_freedreno.so meta.json)

ls -lh "$DIST_DIR/mesa-zink-turnip-arm64-v8a.zip"
echo "Done: mesa-zink-turnip-arm64-v8a.zip (orig names: $LIBDRM_ORIG_NAME, $GALLIUM_ORIG_NAME)"
