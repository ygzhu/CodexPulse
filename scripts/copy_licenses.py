"""Collect the license files for the macOS and Linux dependencies resolved by Cargo."""

import json
import shutil
import sys
from pathlib import Path


def collect(packages, destination):
    for package in packages:
        if package["source"] is None:
            continue
        root = Path(package["manifest_path"]).parent
        name = package["name"]
        if name == "tiktoken-rs":
            # The published crate omits its repository's license file.
            if not (destination / "tiktoken-rs.txt").is_file():
                raise FileNotFoundError("Missing tiktoken-rs license")
            continue
        notices = [item for item in root.iterdir() if item.is_file() and
                   item.name.upper().startswith(("LICENSE", "LICENCE", "NOTICE", "COPYING", "COPYRIGHT"))]
        if not notices:
            raise FileNotFoundError(f"No license file for {name}")
        folder = destination / f"{name}-{package['version']}"
        folder.mkdir()
        for notice in notices:
            shutil.copyfile(notice, folder / notice.name)


if __name__ == "__main__":
    collect(json.load(sys.stdin)["packages"], Path(sys.argv[1]))
