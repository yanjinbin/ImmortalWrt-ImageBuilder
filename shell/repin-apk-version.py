#!/usr/bin/env python3
"""Re-pack a local APK with an explicit higher version string.

Used when an upstream prebuilt APK (e.g. stackia/rtp2httpd v3.17.2) uses a
semver version that sorts lower than OpenWrt feed snapshot versions like
`26.298.29275~c84adb9`. ImageBuilder's FormatPackages breaks on `pkg=ver`
constraints, so bumping the local APK version makes apk select it cleanly.
"""

import json
from pathlib import Path
import subprocess
import sys
import tempfile


SKIPPED_INFO = {"version", "hashes", "installed-size"}


def info_arguments(info, new_version):
    args = ["--info", f"version:{new_version}"]
    for key in sorted(info):
        if key in SKIPPED_INFO:
            continue
        value = info[key]
        if isinstance(value, list):
            value = " ".join(str(item) for item in value)
        args += ["--info", f"{key}:{value}"]
    return args


def script_arguments(scripts, directory):
    args = []
    for name, body in sorted(scripts.items()):
        path = Path(directory, name)
        path.write_text(body, encoding="utf-8")
        args += ["--script", f"{name}:{path}"]
    return args


def repin(apk, source, new_version, output_dir):
    source = Path(source)
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    metadata = json.loads(
        subprocess.check_output([apk, "adbdump", "--format", "json", str(source)], text=True)
    )
    info = metadata["info"]
    output = output_dir / f"{info['name']}-{new_version}.apk"

    with tempfile.TemporaryDirectory(prefix="apk-repin-") as tmp:
        root = Path(tmp, "root")
        root.mkdir()
        subprocess.run(
            [apk, "extract", "--allow-untrusted", "--destination", str(root), str(source)],
            check=True,
            stdout=sys.stderr,
        )

        command = [apk, "mkpkg", "--files", str(root), "--output", str(output)]
        command += info_arguments(info, new_version)
        command += script_arguments(metadata.get("scripts", {}), tmp)
        for trigger in metadata.get("triggers") or []:
            command += ["--trigger", trigger]
        subprocess.run(command, check=True, stdout=sys.stderr)

    print(output)
    return output


if __name__ == "__main__":
    if len(sys.argv) != 5:
        raise SystemExit(f"usage: {sys.argv[0]} <apk-bin> <src.apk> <new-version> <out-dir>")
    repin(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
