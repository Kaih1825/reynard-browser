#!/usr/bin/env python3
# -*- coding: utf-8 -*-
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
info["CFBundleDisplayName"] = "Open in Reynard"
info["NSExtension"]["NSExtensionPointIdentifier"] = "com.apple.ui-services"
path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

# The row's title in each of the app's languages.
for language, title in {'en': 'Open in Reynard', 'zh-Hant': '以 Reynard 開啟', 'zh-Hans': '用 Reynard 打开', 'cs': 'Otevřít v Reynardu', 'de': 'In Reynard öffnen', 'fr': 'Ouvrir dans Reynard', 'ja': 'Reynard で開く', 'ko': 'Reynard에서 열기', 'pl': 'Otwórz w Reynard', 'ru': 'Открыть в Reynard', 'vi': 'Mở trong Reynard'}.items():
    folder = target / f"{language}.lproj"
    folder.mkdir(exist_ok=True)
    (folder / "InfoPlist.strings").write_text(f'"CFBundleDisplayName" = "{title}";\n', encoding="utf-8")
