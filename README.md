# libre-gpu-addons

Automated GitHub Actions builds of Android `arm64-v8a` GPU addon packs for LibreLauncher:

- **`mesa-zink-turnip-arm64-v8a.zip`**
  - `libdrm.so` (minimal, drivers/udev/tests disabled, unversioned SONAME)
  - `libgallium_dri.so` (`freedreno` KGSL + `zink`, from [`artdeell/mesa-unified`](https://github.com/artdeell/mesa-unified) `mojo/26.1-v2`)
  - `libEGL_mesa.so` (EGL/GLESv2 with `_mesa` suffix)
  - `libvulkan_freedreno.so` (standalone Adreno 6xx/7xx/8xx Turnip ICD from upstream [`mesa/mesa`](https://gitlab.freedesktop.org/mesa/mesa) `main`, LTO, zero `libdrm`)
  - `meta.json`
- **`angle-vulkan-arm64-v8a.zip`**
  - `libEGL_angle.so`, `libGLESv2_angle.so` (from [ANGLE](https://chromium.googlesource.com/angle/angle), Vulkan backend only)
  - `meta.json`
- **`manifest.json`**
  - Schema v1 index with release tag, timestamp, versions, commits, file sizes, SHA-256 checksums, and release asset URLs.

Latest manifest URL:

```text
https://github.com/PolskieWin/libre-gpu-addons/releases/latest/download/manifest.json
```

## Runtime Vulkan Overrides

- **Zink**: `ZINK_VULKAN_LIB` -> preloaded `libmjlvlk.so` -> default `libvulkan.so`
- **ANGLE**: `ANGLE_VULKAN_LIB` -> preloaded `libmjlvlk.so` -> default `libvulkan.so`

## ELF Hygiene

Every shipped `.so` passes `scripts/audit-elf.sh`:
- Exact unversioned `SONAME == filename`
- Strict `DT_NEEDED` allowlist (`libc`, `libm`, `libdl`, `liblog`, `libnativewindow`, `libsync`, `libandroid`, `libz`, `libgallium_dri`, `libdrm`, `libGLESv2_angle`)
- Zero `libc++_shared.so`, `libcutils.so`, `libhardware.so`, `libbacktrace.so`, or versioned `.so.[0-9]`

## Build

All compilation runs exclusively on GitHub Actions (`ubuntu-24.04`). See [`.github/workflows/build-addons.yml`](.github/workflows/build-addons.yml).
