#!/usr/bin/env python3
"""Patch Mesa sources for clean Android NDK r29 builds without libcutils/libhardware DT_NEEDED."""

import pathlib
import re
import sys

HARDWARE_SHIM_CPP = """#include <dlfcn.h>
#include <errno.h>
#include <hardware/hardware.h>

extern "C" {

typedef int (*hw_get_module_fn)(const char *id, const struct hw_module_t **module);

int hw_get_module(const char *id, const struct hw_module_t **module)
{
   static hw_get_module_fn real_hw_get_module = nullptr;
   static bool attempted = false;

   if (!attempted) {
      attempted = true;
      void *lib = dlopen("libhardware.so", RTLD_LAZY | RTLD_LOCAL);
      if (lib) {
         real_hw_get_module = reinterpret_cast<hw_get_module_fn>(
            dlsym(lib, "hw_get_module"));
      }
   }

   if (real_hw_get_module)
      return real_hw_get_module(id, module);

   if (module)
      *module = nullptr;
   return -ENOENT;
}

}
"""


def patch_android_stub(root: pathlib.Path) -> None:
    stub_dir = root / "src" / "android_stub"
    meson_file = stub_dir / "meson.build"
    if not meson_file.exists():
        print("[skip] src/android_stub/meson.build not found")
        return

    shim_file = stub_dir / "hardware_dlopen_shim.cpp"
    shim_file.write_text(HARDWARE_SHIM_CPP, encoding="utf-8")
    print("[ok] wrote src/android_stub/hardware_dlopen_shim.cpp")

    text = meson_file.read_text(encoding="utf-8")
    orig = text

    # Strip 'cutils' and 'hardware' from lib_names so lib_names is ['log', 'nativewindow', 'sync']
    m = re.search(r"lib_names\s*=\s*\[([^\]]*)\]", text)
    if m:
        raw_items = [item.strip().strip("'\"") for item in m.group(1).split(",") if item.strip()]
        filtered = [item for item in raw_items if item not in ("cutils", "hardware")]
        if not filtered:
            filtered = ["log", "nativewindow", "sync"]
        new_list = "lib_names = [" + ", ".join(f"'{x}'" for x in filtered) + "]"
        text = text[: m.start()] + new_list + text[m.end() :]
        print(f"[ok] updated lib_names -> {filtered}")

    # Add static hardware_dlopen_shim library and link it into dep_android
    if "hardware_dlopen_shim" not in text:
        anchor = "  dep_android = declare_dependency("
        replacement = """  hardware_dlopen_shim = static_library(
    'hardware_dlopen_shim',
    files('hardware_dlopen_shim.cpp'),
    include_directories : inc_include,
    pic : true,
    install : false,
  )

  dep_android = declare_dependency("""
        if anchor in text:
            text = text.replace(anchor, replacement, 1)
            text = re.sub(
                r"(dep_android\s*=\s*declare_dependency\(\s*link_with\s*:\s*stub_libs,)",
                r"\1\n    link_whole : hardware_dlopen_shim,",
                text,
                count=1,
            )
            print("[ok] wired static hardware_dlopen_shim into dep_android")
        else:
            print("[warn] dep_android anchor not found in src/android_stub/meson.build")

    if text != orig:
        meson_file.write_text(text, encoding="utf-8")


def patch_zink_screen(root: pathlib.Path) -> None:
    zink_file = root / "src" / "gallium" / "drivers" / "zink" / "zink_screen.c"
    if not zink_file.exists():
        print("[skip] zink_screen.c not found")
        return

    text = zink_file.read_text(encoding="utf-8")
    if 'getenv("ZINK_VULKAN_LIB")' in text:
        print("[skip] zink_screen.c already checks ZINK_VULKAN_LIB")
        return

    # Ensure <dlfcn.h> and <stdlib.h> are included on Android
    if "#include <dlfcn.h>" not in text:
        text = text.replace("#include <stdlib.h>", "#include <stdlib.h>\n#ifdef __ANDROID__\n#include <dlfcn.h>\n#endif", 1)
        if "#include <dlfcn.h>" not in text:
            text = "#ifdef __ANDROID__\n#include <dlfcn.h>\n#endif\n" + text

    loader_block = """#ifdef __ANDROID__
   {
      const char *vk_override = getenv("ZINK_VULKAN_LIB");
      if (vk_override && vk_override[0] != '\\0') {
         screen->loader_lib = util_dl_open(vk_override);
         if (!screen->loader_lib)
            mesa_loge("ZINK: failed to load ZINK_VULKAN_LIB='%s'", vk_override);
      }
      if (!screen->loader_lib)
         screen->loader_lib = dlopen("libmjlvlk.so", RTLD_NOLOAD | RTLD_NOW);
      if (!screen->loader_lib)
         screen->loader_lib = util_dl_open(VK_LIBNAME);
   }
#else
   screen->loader_lib = util_dl_open(VK_LIBNAME);
#endif"""

    # Case 1: artdeell/mesa-unified already has libmjlvlk.so block
    pat_unified = re.compile(
        r'[ \t]*screen->loader_lib\s*=\s*dlopen\("libmjlvlk\.so",\s*RTLD_NOLOAD\s*\|\s*RTLD_NOW\);\s*'
        r'if\s*\(\s*!screen->loader_lib\s*\)\s*\{\s*'
        r'(?:mesa_loge\([^;]+;\s*)?'
        r'screen->loader_lib\s*=\s*util_dl_open\(VK_LIBNAME\);\s*'
        r'\}',
        re.MULTILINE,
    )
    if pat_unified.search(text):
        text = pat_unified.sub(lambda _: loader_block, text, count=1)
        zink_file.write_text(text, encoding="utf-8")
        print("[ok] patched zink_screen.c (unified libmjlvlk block -> ZINK_VULKAN_LIB + libmjlvlk.so + VK_LIBNAME)")
        return

    # Case 2: upstream Mesa has plain util_dl_open(VK_LIBNAME)
    pat_plain = re.compile(r"[ \t]*screen->loader_lib\s*=\s*util_dl_open\(VK_LIBNAME\);")
    if pat_plain.search(text):
        text = pat_plain.sub(lambda _: loader_block, text, count=1)
        zink_file.write_text(text, encoding="utf-8")
        print("[ok] patched zink_screen.c (plain VK_LIBNAME -> ZINK_VULKAN_LIB + libmjlvlk.so + VK_LIBNAME)")
        return

    print("[warn] zink_screen.c loader_lib pattern not matched")


def patch_os_misc(root: pathlib.Path) -> None:
    os_misc = root / "src" / "util" / "os_misc.c"
    if not os_misc.exists():
        print("[skip] os_misc.c not found")
        return

    text = os_misc.read_text(encoding="utf-8")
    orig = text

    # Disable any live property_get(...) call (not __system_property_get which lives in libc)
    text = re.sub(
        r"(?<!/\*)(\bproperty_get\s*\([^;]*\))",
        r"/*\1*/0",
        text,
    )

    if text != orig:
        os_misc.write_text(text, encoding="utf-8")
        print("[ok] disabled property_get in src/util/os_misc.c")
    else:
        print("[skip] os_misc.c property_get already disabled or absent")


def patch_cpu_trace(root: pathlib.Path) -> None:
    cpu_trace = root / "src" / "util" / "perf" / "cpu_trace.h"
    if not cpu_trace.exists():
        print("[skip] cpu_trace.h not found")
        return

    text = cpu_trace.read_text(encoding="utf-8")
    orig = text

    # Disable Android atrace block (avoids libcutils/ndk ordering issues)
    text = re.sub(
        r"#elif\s+DETECT_OS_ANDROID\b",
        "#elif 0 /* disabled for standalone Android build */",
        text,
    )

    if text != orig:
        cpu_trace.write_text(text, encoding="utf-8")
        print("[ok] disabled atrace in src/util/perf/cpu_trace.h")
    else:
        print("[skip] cpu_trace.h atrace already disabled or absent")


def patch_ndk_r29_pointers(root: pathlib.Path) -> None:
    """Fix NDK r29 strict C pointer/const compatibility in gralloc and vk_android."""
    # Ensure buffer_handle_t isn't passed with incompatible non-const native_handle_t*
    targets = [
        root / "src" / "util" / "u_gralloc" / "u_gralloc_fallback.c",
        root / "src" / "vulkan" / "runtime" / "vk_android.c",
    ]
    for path in targets:
        if not path.exists():
            continue
        text = path.read_text(encoding="utf-8")
        orig = text

        # Fix hw_get_module cast strictness if missing const
        text = re.sub(
            r"hw_get_module\(\s*GRALLOC_HARDWARE_MODULE_ID,\s*\(const struct hw_module_t \*\*\)",
            "hw_get_module(GRALLOC_HARDWARE_MODULE_ID, (const hw_module_t **)",
            text,
        )
        # Ensure gr_mod->lock_ycbcr / unlock receives buffer_handle_t cast only if needed
        if path.name == "u_gralloc_fallback.c":
            text = text.replace(
                "gr_mod->lock_ycbcr(gr_mod, hnd->handle,",
                "gr_mod->lock_ycbcr(gr_mod, (buffer_handle_t)hnd->handle,",
            )
            text = text.replace(
                "gr_mod->unlock(gr_mod, hnd->handle);",
                "gr_mod->unlock(gr_mod, (buffer_handle_t)hnd->handle);",
            )
        if path.name == "vk_android.c":
            # Fix older/newer const mismatch in AHardwareBuffer_getNativeHandle -> native_handle_t *
            text = re.sub(
                r"\b(native_handle_t\s*\*\s*\w+\s*=\s*AHardwareBuffer_getNativeHandle\()",
                lambda m: m.group(0) if text[max(0, m.start() - 6) : m.start()] == "const " else "const " + m.group(1),
                text,
            )

        if text != orig:
            path.write_text(text, encoding="utf-8")
            print(f"[ok] applied NDK r29 pointer fixes to {path.relative_to(root)}")
        else:
            print(f"[skip] no NDK r29 pointer changes needed in {path.relative_to(root)}")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <mesa-src-dir>", file=sys.stderr)
        return 1
    root = pathlib.Path(sys.argv[1]).resolve()
    if not (root / "meson.build").exists():
        print(f"Not a Mesa source tree: {root}", file=sys.stderr)
        return 1

    patch_android_stub(root)
    patch_zink_screen(root)
    patch_os_misc(root)
    patch_cpu_trace(root)
    patch_ndk_r29_pointers(root)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
