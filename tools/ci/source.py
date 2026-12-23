#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Writes the SideStore source for the latest cloud build.

Usage: source.py <ipa> <build number> <out.json>   (GITHUB_REPOSITORY=owner/name)
"""
import datetime
import json
import os
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parents[2]
ipa, build, out = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3])
repository = os.environ["GITHUB_REPOSITORY"]
config = (root / "browser/Configuration/Reynard.xcconfig").read_text()
version = re.search(r"^CURRENT_VERSION = (\S+)", config, re.M).group(1)

source = json.loads((root / ".github/workflows/scripts/source.json").read_text())
source.update(
    name="Reynard (fork)",
    identifier="io.github." + repository.replace("/", ".").lower(),
    website=f"https://github.com/{repository}",
    subtitle="Reynard with extra features, built by GitHub Actions",
    news=[],
)
app = source["apps"][0]
app["appPermissions"]["privacy"]["NSFaceIDUsageDescription"] = "Face ID unlocks the hidden profile and Bitwarden."
app["versions"] = [{
    "version": version,
    "buildVersion": build,
    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": f"Build {build}",
    "downloadURL": f"https://github.com/{repository}/releases/download/sidestore/Reynard.ipa",
    "size": ipa.stat().st_size,
    "minOSVersion": "17.4",
}]
app.pop("trollstore", None)
app.pop("jailbroken", None)
out.write_text(json.dumps(source, indent=2) + "\n")
