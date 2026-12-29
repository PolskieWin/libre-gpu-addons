#!/usr/bin/env bash
# Enforce exact unversioned SONAME == filename and strict DT_NEEDED allowlist.
set -euo pipefail

if [ "$#" -lt 1 ]; then
    echo "Usage: $0 <file.so> [file2.so ...]" >&2
    exit 1
fi

READELF="${READELF:-llvm-readelf}"
if ! command -v "$READELF" >/dev/null 2>&1; then
    READELF="readelf"
fi

ALLOWLIST=(
    "libc.so"
    "libm.so"
    "libdl.so"
    "liblog.so"
    "libnativewindow.so"
    "libsync.so"
    "libandroid.so"
    "libz.so"
    "libgallium_dri.so"
    "libdrm.so"
    "libGLESv2_angle.so"
)

FORBIDDEN_EXACT=(
    "libc++_shared.so"
    "libcutils.so"
    "libhardware.so"
    "libbacktrace.so"
)

is_allowed() {
    local target="$1"
    for allowed in "${ALLOWLIST[@]}"; do
        if [ "$target" = "$allowed" ]; then
            return 0
        fi
    done
    return 1
}

is_forbidden() {
    local target="$1"
    for bad in "${FORBIDDEN_EXACT[@]}"; do
        if [ "$target" = "$bad" ]; then
            return 0
        fi
    done
    return 1
}

status=0
for so in "$@"; do
    if [ ! -f "$so" ]; then
        echo "[FAIL] Missing file: $so" >&2
        status=1
        continue
    fi

    base="$(basename "$so")"
    echo "=== Auditing $base ==="

    dyn="$("$READELF" -d "$so")"

    # Check SONAME
    soname="$(printf '%s\n' "$dyn" | sed -n 's/.*(SONAME).*Library soname: \[\(.*\)\].*/\1/p' | head -n1)"
    if [ -z "$soname" ]; then
        echo "[FAIL] $base: missing DT_SONAME" >&2
        status=1
    elif [ "$soname" != "$base" ]; then
        echo "[FAIL] $base: SONAME '$soname' != filename '$base'" >&2
        status=1
    else
        echo "  SONAME: $soname (OK)"
    fi

    if printf '%s' "$soname" | grep -Eq '\.so\.[0-9]'; then
        echo "[FAIL] $base: versioned SONAME '$soname'" >&2
        status=1
    fi

    # Check DT_NEEDED
    mapfile -t needed < <(printf '%s\n' "$dyn" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\].*/\1/p')
    for lib in "${needed[@]}"; do
        if [ -z "$lib" ]; then
            continue
        fi
        if is_forbidden "$lib"; then
            echo "[FAIL] $base: forbidden DT_NEEDED '$lib'" >&2
            status=1
        elif printf '%s' "$lib" | grep -Eq '\.so\.[0-9]'; then
            echo "[FAIL] $base: versioned DT_NEEDED '$lib'" >&2
            status=1
        elif ! is_allowed "$lib"; then
            echo "[FAIL] $base: disallowed DT_NEEDED '$lib' (not in allowlist)" >&2
            status=1
        else
            echo "  NEEDED: $lib (OK)"
        fi
    done
done

if [ "$status" -ne 0 ]; then
    echo "ELF audit FAILED." >&2
    exit 1
fi
echo "ELF audit PASSED for all $# file(s)."
