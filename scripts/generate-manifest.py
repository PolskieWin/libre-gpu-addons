#!/usr/bin/env python3
"""Generate dist/manifest.json for published LibreLauncher GPU addon zips."""

import argparse
import datetime
import hashlib
import json
import pathlib


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--dist-dir", required=True)
    parser.add_argument("--repo", required=True, help="owner/repo")
    parser.add_argument("--release-tag", required=True)
    args = parser.parse_args()

    dist = pathlib.Path(args.dist_dir).resolve()
    addons = {}

    for key in ("mesa-zink-turnip", "angle-vulkan"):
        info_path = dist / f"{key}.buildinfo.json"
        if not info_path.exists():
            raise FileNotFoundError(f"Missing buildinfo: {info_path}")
        info = json.loads(info_path.read_text(encoding="utf-8"))
        zip_path = dist / info["filename"]
        if not zip_path.exists():
            raise FileNotFoundError(f"Missing addon archive: {zip_path}")

        url = f"https://github.com/{args.repo}/releases/download/{args.release_tag}/{info['filename']}"
        addons[key] = {
            "filename": info["filename"],
            "version": info["version"],
            "commit": info["commit"],
            "abi": info["abi"],
            "size": zip_path.stat().st_size,
            "sha256": sha256_file(zip_path),
            "url": url,
            "contents": info["contents"],
        }

    manifest = {
        "schemaVersion": 1,
        "releaseTag": args.release_tag,
        "builtAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "addons": addons,
    }

    out_path = dist / "manifest.json"
    out_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"[ok] wrote {out_path}")
    print(json.dumps(manifest, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
