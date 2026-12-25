"""Writes the release policy into the appcast: update_policy.py appcast policy version."""
import os
import sys


def build(version):
    major, minor, patch = (int(part) for part in version.split("."))
    return major * 10000 + minor * 100 + patch


def apply(xml, policy, version):
    tags = ""
    for key, tag in (("critical_below", '<sparkle:criticalUpdate sparkle:version="{}"/>'),
                     ("minimum", "<yattMinimumBuild>{}</yattMinimumBuild>")):
        value = policy.get(key, "")
        if not value:
            continue
        if build(value) > build(version):
            raise SystemExit(f"error: {key}={value} is newer than the release {version}")
        tags += "    " + tag.format(build(value)) + "\n        "
        print(f"    {key}: below {value}")
    if tags and "</item>" not in xml:
        raise SystemExit("error: appcast has no item")
    return xml.replace("</item>", tags + "</item>") if tags else xml


if __name__ == "__main__":
    appcast, path, version = sys.argv[1:]
    with open(path) as file:
        lines = (line.strip() for line in file)
        policy = dict(line.split("=", 1) for line in lines if "=" in line and not line.startswith("#"))
    for key, env in (("critical_below", "CRITICAL_BELOW"), ("minimum", "MIN_VERSION")):
        override = os.environ.get("CHERRY_" + env) or os.environ.get("YATT_" + env)
        if override is not None:
            policy[key] = override.strip()
    with open(appcast) as file:
        xml = file.read()
    with open(appcast, "w") as file:
        file.write(apply(xml, policy, version))
