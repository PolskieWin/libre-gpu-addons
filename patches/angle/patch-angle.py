#!/usr/bin/env python3
"""Patch ANGLE for dynamic Vulkan ICD loading and GLES 3.x without VK_EXT_provoking_vertex."""

import pathlib
import re
import sys


def patch_libvulkan_loader(root: pathlib.Path) -> None:
    loader = root / "src" / "common" / "vulkan" / "libvulkan_loader.cpp"
    if not loader.exists():
        raise FileNotFoundError(f"Missing {loader}")

    text = loader.read_text(encoding="utf-8")
    if 'getenv("ANGLE_VULKAN_LIB")' in text:
        print("[skip] libvulkan_loader.cpp already patched")
        return

    # Add <cstdlib> and <dlfcn.h> includes
    includes = "#include <cstdlib>\n#include <dlfcn.h>\n"
    anchor = '#include "common/system_utils.h"\n'
    if anchor in text:
        text = text.replace(anchor, anchor + "\n" + includes, 1)
    else:
        text = includes + text

    # Inject ANGLE_VULKAN_LIB + libmjlvlk.so lookup at start of OpenLibVulkan()
    inject = """#if defined(__ANDROID__)
    if (const char *vkOverride = std::getenv("ANGLE_VULKAN_LIB"))
    {
        if (vkOverride[0] != '\\0')
        {
            if (void *overrideLib = dlopen(vkOverride, RTLD_NOW | RTLD_LOCAL))
            {
                return overrideLib;
            }
        }
    }
    if (void *preloadedLib = dlopen("libmjlvlk.so", RTLD_NOLOAD | RTLD_NOW))
    {
        return preloadedLib;
    }
#endif

"""
    fn_pat = re.compile(r"(void\s*\*\s*OpenLibVulkan\s*\(\s*\)\s*\{\s*)")
    if not fn_pat.search(text):
        raise RuntimeError("Could not find OpenLibVulkan() in libvulkan_loader.cpp")
    text = fn_pat.sub(lambda m: m.group(1) + inject, text, count=1)

    loader.write_text(text, encoding="utf-8")
    print("[ok] patched src/common/vulkan/libvulkan_loader.cpp")


def patch_vk_renderer(root: pathlib.Path) -> None:
    renderer = root / "src" / "libANGLE" / "renderer" / "vulkan" / "vk_renderer.cpp"
    if not renderer.exists():
        raise FileNotFoundError(f"Missing {renderer}")

    text = renderer.read_text(encoding="utf-8")

    # Disable the ES 2.0 downgrade when VK_EXT_provoking_vertex is absent.
    pat = re.compile(
        r"(//\s*VK_EXT_provoking_vertex[^\n]*\n\s*)"
        r"if\s*\(\s*!mFeatures\.provokingVertex\.enabled\s*\)\s*"
        r"\{\s*maxVersion\s*=\s*LimitVersionTo\(maxVersion,\s*\{2,\s*0\}\);\s*\}",
        re.MULTILINE,
    )
    if pat.search(text):
        text = pat.sub(
            r"\1// Patched by libre-gpu-addons: do not downgrade to ES 2.0 without VK_EXT_provoking_vertex.\n"
            r"    /*\n"
            r"    if (!mFeatures.provokingVertex.enabled)\n"
            r"    {\n"
            r"        maxVersion = LimitVersionTo(maxVersion, {2, 0});\n"
            r"    }\n"
            r"    */",
            text,
            count=1,
        )
        renderer.write_text(text, encoding="utf-8")
        print("[ok] patched provoking_vertex ES 2.0 downgrade in vk_renderer.cpp")
        return

    if "Patched by libre-gpu-addons" in text:
        print("[skip] vk_renderer.cpp already patched")
        return

    # Fallback pattern without comment
    pat_nocomment = re.compile(
        r"if\s*\(\s*!mFeatures\.provokingVertex\.enabled\s*\)\s*"
        r"\{\s*maxVersion\s*=\s*LimitVersionTo\(maxVersion,\s*\{2,\s*0\}\);\s*\}",
        re.MULTILINE,
    )
    if pat_nocomment.search(text):
        text = pat_nocomment.sub(
            "// Patched by libre-gpu-addons: do not downgrade to ES 2.0 without VK_EXT_provoking_vertex.\n"
            "    /*\n"
            "    if (!mFeatures.provokingVertex.enabled)\n"
            "    {\n"
            "        maxVersion = LimitVersionTo(maxVersion, {2, 0});\n"
            "    }\n"
            "    */",
            text,
            count=1,
        )
        renderer.write_text(text, encoding="utf-8")
        print("[ok] patched provoking_vertex ES 2.0 downgrade (fallback) in vk_renderer.cpp")
        return

    raise RuntimeError("Could not find provokingVertex ES 2.0 downgrade in vk_renderer.cpp")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <angle-src-dir>", file=sys.stderr)
        return 1
    root = pathlib.Path(sys.argv[1]).resolve()
    patch_libvulkan_loader(root)
    patch_vk_renderer(root)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
