#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Adds browser.windows to a built GeckoView.framework (plain files, no engine build).

Usage: apply.py <path to GeckoView.framework>
"""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
root = pathlib.Path(sys.argv[1]) / "Frameworks"
content = root / "chrome/geckoview/content"

shutil.copy(here / "ext-windows.js", content / "ext-windows.js")
shutil.copy(here / "windows.json", content / "schemas/windows.json")

registry = content / "ext-android.json"
modules = json.loads(registry.read_text())
modules["windows"] = {
    "url": "chrome://geckoview/content/ext-windows.js",
    "schema": "chrome://geckoview/content/schemas/windows.json",
    "scopes": ["addon_parent"],
    "paths": [["windows"]],
}
registry.write_text(json.dumps(modules, indent=2) + "\n")

# Desktop extensions pass `highlighted` to tabs.update, and the Android schema
# rejects the whole call for it. Accept it; the implementation ignores it.
tabs = content / "schemas/tabs.json"
text, count = re.subn(r'"unsupported": true,(\s*"type": "boolean",\s*"optional": true,\s*"description": "Adds or removes the tab from the current selection.")', r'\1', tabs.read_text())
assert count == 1 or '"Adds or removes the tab from the current selection."' in text
tabs.write_text(text)

# Tampermonkey passes `openerTabId` to tabs.create (its Dashboard and script
# install pages), and the whole call is rejected. Accept it; it is ignored.
text = tabs.read_text()
text = re.sub(r'("openerTabId": \{\s*)"unsupported": true,\s*(?="type": "integer",\s*"minimum": 0,\s*"optional": true,\s*"description": "The ID of the tab that opened this tab\. If specified)', r'\1', text)
assert not re.search(r'"openerTabId": \{\s*"unsupported": true,[^}]*If specified', text)
tabs.write_text(text)

# Bitwarden registers its passkey scripts again on every sign-in without removing
# the previous ones, and each copy answers the page: one request then opens several
# windows that cancel each other. Keep one of identical registrations.
scripts = root / "chrome/toolkit/content/extensions/parent/ext-contentScripts.js"
text = scripts.read_text()
if "Reynard: drop identical" not in text:
    anchor_js = "          parentScriptsMap.set(scriptId, contentScript);\n"
    assert text.count(anchor_js) == 1
    text = text.replace(anchor_js, """          // Reynard: drop identical earlier registrations.
          const key = JSON.stringify(contentScript.serialize());
          const stale = [];
          for (const [id, other] of parentScriptsMap) {
            if (JSON.stringify(other.serialize()) === key) {
              stale.push(id);
              parentScriptsMap.delete(id);
              extension.registeredContentScripts.delete(id);
              other.destroy();
            }
          }
          if (stale.length) {
            extension.broadcast("Extension:UnregisterContentScripts", {
              id: extension.id,
              scriptIds: stale,
            });
          }

""" + anchor_js)
    scripts.write_text(text)

# Extension popups are written for desktop widths (Bitwarden asks for 480px). On a
# narrower sheet the whole page grows: content sits off-center and can be dragged.
android = root / "chrome/geckoview/content/ext-android.js"
if not android.exists():
    android = next(root.rglob("ext-android.js"))
text = android.read_text()
if "Reynard: fit extension pages" not in text:
    android.write_text(text + """
// Reynard: fit extension pages to the screen.
{
  const sheets = Cc["@mozilla.org/content/style-sheet-service;1"].getService(
    Ci.nsIStyleSheetService
  );
  const uri = Services.io.newURI(
    "data:text/css," +
      encodeURIComponent(
        '@-moz-document url-prefix("moz-extension://") {' +
          " html, body { min-width: 0 !important; max-width: 100% !important; } }"
      )
  );
  if (!sheets.sheetRegistered(uri, sheets.USER_SHEET)) {
    sheets.loadAndRegisterSheet(uri, sheets.USER_SHEET);
  }
}
""")

# The extension process crashes, then spins, inside js::jit::ICCacheIRStub::trace
# while running Bitwarden. Interpret JavaScript only until the faulty tier is known
# (WebAssembly keeps working). This slows every page down.
prefs = root / "defaults/pref/mobile.js"
if not prefs.exists():
    prefs = next(root.rglob("defaults/pref/mobile.js"))
text = prefs.read_text()
# REYNARD_JS_JIT=1 keeps the JavaScript JIT, to try an engine with the crash fix.
if os.environ.get("REYNARD_JS_JIT") != "1" and "Reynard: interpreter only" not in text:
    prefs.write_text(text + """
// Reynard: interpreter only.
pref("javascript.options.ion", false);
pref("javascript.options.baselinejit", false);
pref("javascript.options.blinterp", false);
""")

# Let the official Bitwarden extension, and no other, reach the app over native
# messaging (Face ID unlock). Same change as patches/toolkit for a built engine.
modules_dir = root / "modules"
if "REYNARD_NATIVE_MESSAGING_ID" not in (modules_dir / "Extension.sys.mjs").read_text():
    subprocess.run(
        ["patch", "-p4", "--no-backup-if-mismatch", "-i", str(here / "bitwarden-native-messaging.diff")],
        cwd=modules_dir,
        check=True,
    )

# Page translation: the engine ships it, but leaves it off. Its support check runs
# WebAssembly in the app process, which iOS does not allow (translating itself
# happens in a content process), and it treats only Android as having no desktop
# tab strip.
parent = next(root.rglob("TranslationsParent.sys.mjs"))
text = parent.read_text()
if "Reynard: translations on iOS" not in text:
    text = text.replace('AppConstants.platform === "android"', '["android", "ios"].includes(AppConstants.platform)')
    text = text.replace('AppConstants.platform !== "android"', '!["android", "ios"].includes(AppConstants.platform)')
    marker = "  static getIsTranslationsEngineSupported() {\n"
    assert text.count(marker) == 1
    text = text.replace(marker, marker + """    // Reynard: translations on iOS.
    if (AppConstants.platform === "ios") {
      return true;
    }
""")
    parent.write_text(text)
text = prefs.read_text()
if "browser.translations.enable" not in text:
    prefs.write_text(text + 'pref("browser.translations.enable", true);\n')

# On iOS 27 every WebAssembly.Memory fails with "out of memory" (Bitwarden then
# says WebAssembly is unsupported) unless the large per-memory reservation is off.
text = prefs.read_text()
if "javascript.options.wasm_disable_huge_memory" not in text:
    prefs.write_text(text + 'pref("javascript.options.wasm_disable_huge_memory", true);\n')

# Into Chinese, Japanese or Korean the model often returns a link's tag empty, and
# the engine then keeps the original English, which piles up in front of the
# translated sentence that already says it. Drop that leftover text instead.
merger = next(root.rglob("translations-document.sys.mjs"))
text = merger.read_text(encoding="utf-8")
if "Reynard: no leftover originals" not in text:
    anchor_js = "              removeTextNodes(liveElement);\n            }\n          }\n"
    assert text.count(anchor_js) == 1
    text = text.replace(anchor_js, anchor_js + """          // Reynard: no leftover originals.
          if (
            /^(zh|ja|ko)\\b/.test(element.ownerDocument.documentElement.lang) &&
            ["A", "SPAN", "B", "I", "EM", "STRONG"].includes(liveElement.tagName)
          ) {
            removeTextNodes(liveElement);
          }
""")
    merger.write_text(text, encoding="utf-8")

# The model also closes a footnote's or a link's tag too late in those languages,
# which turns a whole sentence into tiny superscript. A translation much longer
# than the original is out of place: keep it as ordinary text.
text = merger.read_text(encoding="utf-8")
if "Reynard: misplaced sentences" not in text:
    anchor_js = "        if (isNodeTextEmpty(translatedNode) && !isNodeTextEmpty(liveElement)) {\n"
    assert text.count(anchor_js) == 1
    text = text.replace(anchor_js, """        // Reynard: misplaced sentences.
        if (/^(zh|ja|ko)\\b/.test(element.ownerDocument.documentElement.lang)) {
          const before = liveElement.textContent.trim().length;
          const after = translatedNode.textContent.trim().length;
          const footnote = liveElement.tagName === "SUP";
          // The model often repeats a footnote further on; show it once, as it was.
          const repeated =
            footnote &&
            translatedNodes.filter(
              other => getDataset(asElement(other))?.mozTranslationsId === liveElementId
            ).length > 1;
          if (
            repeated ||
            (footnote && after > before + 4) ||
            (liveElement.tagName === "A" && after > before * 1.5 + 6)
          ) {
            let sentence = translatedNode.textContent;
            if (footnote) {
              sentence = /^[\\[\\]\\d\\s,]*$/.test(sentence)
                ? ""
                : sentence.replace(/\\[?\\d*\\]\\s*$/, "");
            }
            liveTree.appendChild(element.ownerDocument.createTextNode(sentence));
            // A clone means the footnote is already in place.
            if (footnote && !clonedNodes.has(liveElementId)) {
              liveTree.appendChild(liveElement);
            }
            continue;
          }
        }

""" + anchor_js)
    merger.write_text(text, encoding="utf-8")

# Where the model puts a link's tags in Chinese, Japanese or Korean is unreliable:
# links vanish or cover the wrong words. Translate each link's text on its own,
# find that in the finished sentence, and put the link there.
text = merger.read_text(encoding="utf-8")
if "Reynard: relink" not in text:
    call = "            updateElement(translationsDocument, targetElement);\n"
    method = "  #pauseMutationObserverAndThen(callback) {\n"
    assert text.count(call) == 1 and text.count(method) == 1
    text = text.replace(call, r"""            // Reynard: relink. Note the links before the merge changes them.
            const root = targetElement.ownerDocument.documentElement;
            const whole = targetElement.textContent;
            const links = /^(zh|ja|ko)\b/.test(root.lang)
              ? [...targetElement.querySelectorAll("a[href]")]
                  .filter(
                    a =>
                      !a.closest("sup") &&
                      !a.querySelector("img, svg, sup") &&
                      /\p{L}/u.test(a.textContent)
                  )
                  .map(a => ({
                    a,
                    source: a.textContent.trim(),
                    at: whole.indexOf(a.textContent.trim()) / whole.length,
                    bold: !!a.closest("b, strong"),
                  }))
              : [];
""" + call + """            if (links.length) {
              this.#relinkTranslation(targetElement, links);
            }
""")
    text = text.replace(method, r"""  async #relinkTranslation(element, links) {
    const translated = await Promise.all(
      links.map(async link => {
        const result = await this.#tryTranslate(
          link.a,
          link.source,
          false /* isHTML */,
          this.#lastTranslationId++,
          TranslationScheduler.P1
        );
        const text = (result ?? "").replace(/^[\s\p{P}]+|[\s\p{P}]+$/gu, "");
        return { ...link, text };
      })
    );
    if (!element.isConnected) {
      return;
    }
    this.#pauseMutationObserverAndThen(() => {
      // Prefer the translated words; names are often left as they were.
      // A name is often spelled a little differently inside the sentence, so
      // fall back to the stretch of text most like the words translated alone.
      // Only text a link can go on counts: not a footnote, nor the bold page name.
      const usable = bold => {
        const walker = element.ownerDocument.createTreeWalker(element, 4);
        let text = "";
        for (let node; (node = walker.nextNode()); ) {
          if (!node.parentElement.closest(bold ? "sup" : "sup, b, strong")) {
            text += node.data;
          }
        }
        return text;
      };
      const similar = (wanted, whole) => {
        if (!/[\u3040-\u9fff\uac00-\ud7af]/.test(wanted)) {
          return undefined;
        }
        const common = (a, b) => {
          let row = new Array(b.length + 1).fill(0);
          for (const char of a) {
            const next = [0];
            for (let j = 0; j < b.length; j++) {
              next.push(char === b[j] ? row[j] + 1 : Math.max(next[j], row[j + 1]));
            }
            row = next;
          }
          return row[b.length];
        };
        let best;
        let score = 0.6;
        for (let i = whole.indexOf(wanted[0]); i >= 0; i = whole.indexOf(wanted[0], i + 1)) {
          for (let length = 2; length <= wanted.length + 2; length++) {
            const part = whole.slice(i, i + length);
            if (/[\s,.，。、()（）《》〈〉「」]/.test(part)) {
              break;
            }
            const shared = common(part, wanted);
            // A stretch as long as the name beats one cut a character short.
            const likeness =
              (2 * shared) / (part.length + wanted.length) +
              (part.length === wanted.length ? 0.1 : 0);
            if (
              shared >= 2 &&
              (shared >= 3 || part.at(-1) === wanted.at(-1)) &&
              likeness > score
            ) {
              best = part;
              score = likeness;
            }
          }
        }
        return best;
      };
      const found = translated.map(link => {
        const area = usable(link.bold);
        const match =
          [link.text, link.source].find(c => c && area.includes(c)) ??
          (link.text ? similar(link.text, area) : undefined);
        return { ...link, match };
      });
      for (const { a, match, text } of found) {
        // Take out links being moved, emptied ones, and ones stretched over a sentence.
        const length = a.textContent.trim().length;
        if (element.contains(a) && (match || !length || length > text.length * 2 + 6)) {
          a.replaceWith(...a.childNodes);
        }
      }
      element.normalize();
      const present = found
        .filter(link => link.match)
        .sort((x, y) => y.match.length - x.match.length);
      for (const { a, match: text, at, bold } of present) {
        // Of several matches, take the one closest to where the link was.
        const walker = element.ownerDocument.createTreeWalker(element, 4);
        const total = element.textContent.length;
        let best = null;
        for (let node, before = 0; (node = walker.nextNode()); before += node.length) {
          // The page's own name is in bold and is not where a link belongs.
          if (node.parentElement.closest(bold ? "a, sup" : "a, sup, b, strong")) {
            continue;
          }
          for (let i = node.data.indexOf(text); i >= 0; i = node.data.indexOf(text, i + 1)) {
            const distance = Math.abs((before + i) / total - at);
            if (!best || distance < best.distance) {
              best = { node, i, distance };
            }
          }
        }
        if (best) {
          const range = best.node.splitText(best.i);
          range.splitText(text.length);
          a.textContent = text;
          range.replaceWith(a);
        }
      }
      // No link may be lost: list the ones with no place after the paragraph.
      const unplaced = found.filter(
        ({ a }) => !(element.contains(a) && a.textContent.trim())
      );
      if (unplaced.length) {
        const note = element.ownerDocument.createElement("small");
        note.append(" 〔");
        unplaced.forEach(({ a, source }, i) => {
          a.textContent = source;
          note.append(...(i ? ["・", a] : [a]));
        });
        note.append("〕");
        element.append(note);
      }
    });
  }

""" + method)
    merger.write_text(text, encoding="utf-8")

# Makes Gecko drop its startup cache, which would otherwise keep the old files.
(root / ".purgecaches").touch()
