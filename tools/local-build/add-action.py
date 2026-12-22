#!/usr/bin/env python3
"""Adds an "Open in Reynard" row to the share sheet's action list, by copying the
OpenIn share extension as an action extension. Usage: add-action.py <Reynard.app>"""
import pathlib, plistlib, shutil, sys

plugins = pathlib.Path(sys.argv[1]) / "PlugIns"
source, target = plugins / "OpenIn.appex", plugins / "OpenInAction.appex"
assert source.is_dir() and not target.exists()
shutil.copytree(source, target)
path = target / "Info.plist"
info = plistlib.loads(path.read_bytes())
info["CFBundleIdentifier"] += "Action"
info["CFBundleDisplayName"] = "以 Reynard 開啟"
info["NSExtension"]["NSExtensionPointIdentifier"] = "com.apple.ui-services"
path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
