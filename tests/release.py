"""Verify the manifest and the release packages served by the router updater."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import tarfile


ROOT = Path(__file__).resolve().parents[1]
PLATFORMS = ("arm", "hnd", "hnd_v8", "ipq32", "ipq64", "mtk", "qca")


def version_tuple(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError(f"Invalid version: {version!r}")
    return tuple(map(int, version.split(".")))


def verify(previous_version):
    version = (ROOT / "fancyss/ss/version").read_text().strip()
    release = version_tuple(version)
    if previous_version and release <= version_tuple(previous_version):
        raise ValueError(f"{version} must be newer than {previous_version}")
    packages = ROOT / "packages"
    manifest = json.loads((packages / "version.json.js").read_text())
    if (manifest["name"], manifest["repository"], manifest["version"]) != (
        "fancyss", "hyhanyue/fancyss", version
    ):
        raise ValueError("Manifest disagrees with this repository or source version")
    for platform in PLATFORMS:
        for edition in ("full", "lite"):
            key = f"{platform}_{edition}"
            archive = packages / f"fancyss_{key}.tar.gz"
            digest = hashlib.md5(archive.read_bytes()).hexdigest()
            if digest != manifest["md5_" + key]:
                raise ValueError(f"{archive.name}: checksum mismatch")
            with tarfile.open(archive, "r:gz") as bundle:
                installed = bundle.extractfile("shadowsocks/ss/version").read().decode().strip()
                page = bundle.extractfile("shadowsocks/webs/Module_shadowsocks.asp").read().decode()
                if installed != version:
                    raise ValueError(f"{archive.name}: contains version {installed!r}")
                for field, value in (("ARCH", platform), ("TYPE", edition), ("EXTA", "")):
                    if f'var PKG_{field}="{value}"' not in page.splitlines():
                        raise ValueError(f"{archive.name}: incorrect PKG_{field}")
    print(f"Verified fancyss {version}: all 14 release packages")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous-version", help="Require a version greater than this release")
    try:
        verify(parser.parse_args().previous_version)
    except (KeyError, OSError, ValueError, tarfile.TarError) as error:
        sys.exit(str(error))
