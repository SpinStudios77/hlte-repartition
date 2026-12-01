#!/usr/bin/env python3
"""Build hlte-System-3.5GiB.zip (apply) and hlte-System-3.5GiB-check.zip (read-only)."""
import hashlib, pathlib, zipfile

ROOT = pathlib.Path(__file__).resolve().parent
PKG = ROOT / "package"
OUT = ROOT / "out"
FILES = [
    "META-INF/com/google/android/update-binary",
    "META-INF/com/google/android/updater-script",
    "tools/repartition.sh",
]

OUT.mkdir(exist_ok=True)
for name in ("hlte-System-3.5GiB.zip", "hlte-System-3.5GiB-check.zip"):
    path = OUT / name
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        for rel in FILES:
            data = (PKG / rel).read_bytes().replace(b"\r\n", b"\n")
            info = zipfile.ZipInfo(rel, date_time=(2026, 12, 1, 0, 0, 0))
            info.external_attr = 0o100755 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(info, data)
        if "check" in name:
            info = zipfile.ZipInfo("tools/CHECK_ONLY", date_time=(2026, 12, 1, 0, 0, 0))
            z.writestr(info, b"read-only preflight package\n")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    (OUT / (name + ".sha256")).write_text(f"{digest}  {name}\n")
    print(digest, name)
