import json
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APK_PATH = os.path.join(ROOT, "StreamMax.apk")
VERSION_JSON_PATH = os.path.join(ROOT, "version.json")
INDEX_HTML_PATH = os.path.join(ROOT, "index.html")


def sync_metadata():
    if not os.path.exists(APK_PATH):
        raise FileNotFoundError(f"Release APK not found at {APK_PATH}")

    size_bytes = os.path.getsize(APK_PATH)
    size_mb = round(size_bytes / (1024 * 1024), 1)

    with open(VERSION_JSON_PATH, "r", encoding="utf-8") as f:
        ver = json.load(f)

    ver["file_size_mb"] = size_mb
    version_name = ver.get("version_name", "1.0.4")

    with open(VERSION_JSON_PATH, "w", encoding="utf-8") as f:
        json.dump(ver, f, indent=2, ensure_ascii=False)
        f.write("\n")

    with open(INDEX_HTML_PATH, "r", encoding="utf-8") as f:
        html = f.read()

    updated_html = re.sub(
        r"Version\s+[0-9]+\.[0-9]+\.[0-9]+\s+•\s+[0-9]+(?:\.[0-9]+)?\s+MB",
        f"Version {version_name} • {size_mb} MB",
        html,
    )

    with open(INDEX_HTML_PATH, "w", encoding="utf-8") as f:
        f.write(updated_html)

    print(f"Synced release metadata: version={version_name}, size={size_mb} MB ({size_bytes} bytes)")


if __name__ == "__main__":
    sync_metadata()
