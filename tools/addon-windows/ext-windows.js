/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

"use strict";

// The browser.windows API for GeckoView. Every GeckoView window holds exactly
// one tab, so windows.create opens a new session and the app presents popup
// windows as a panel.

ChromeUtils.defineESModuleGetters(this, {
  GeckoViewTabBridge: "resource://gre/modules/GeckoViewTab.sys.mjs",
});

// Outer window IDs of the windows that windows.create opened.
const createdWindows = new Set();

this.windows = class extends ExtensionAPI {
  getAPI(context) {
    const { extension } = context;
    const { windowManager } = extension;

    function findWindow(windowId) {
      const window = windowTracker.getWindow(windowId, context, false);
      if (!window) {
        throw new ExtensionError(`Invalid window ID: ${windowId}`);
      }
      return window;
    }

    function convert(window, getInfo) {
      return windowManager.getWrapper(window).convert(getInfo);
    }

    const windowEvent = (name, register) =>
      new EventManager({ context, name, register }).api();

    return {
      windows: {
        onCreated: windowEvent("windows.onCreated", fire => {
          const listener = window => fire.async(convert(window));
          windowTracker.addOpenListener(listener);
          return () => windowTracker.removeOpenListener(listener);
        }),

        onRemoved: windowEvent("windows.onRemoved", fire => {
          const listener = window => fire.async(windowTracker.getId(window));
          windowTracker.addCloseListener(listener);
          return () => windowTracker.removeCloseListener(listener);
        }),

        onFocusChanged: windowEvent("windows.onFocusChanged", () => () => {}),

        async get(windowId, getInfo) {
          return convert(findWindow(windowId), getInfo);
        },

        async getCurrent(getInfo) {
          // A created window is its own current window. Without this it would
          // resolve to the page behind it, and closing "itself" would close that.
          const own = context.xulBrowser?.documentGlobal;
          const window =
            own && createdWindows.has(own.docShell.outerWindowID)
              ? own
              : windowTracker.getCurrentWindow(context);
          return convert(window, getInfo);
        },

        async getLastFocused(getInfo) {
          return convert(windowTracker.topWindow, getInfo);
        },

        async getAll(getInfo) {
          return Array.from(windowManager.getAll(context), window =>
            window.convert(getInfo)
          );
        },

        async create(createData) {
          let url = createData?.url;
          if (Array.isArray(url)) {
            url = url[0];
          }
          url = url ? context.uri.resolve(url) : "about:blank";

          // Only the extension's own pages may be shown in a new window.
          if (url !== "about:blank" && !url.startsWith(extension.baseURL)) {
            throw new ExtensionError(`Illegal URL: ${url}`);
          }

          const nativeTab = await GeckoViewTabBridge.createNewTab({
            extensionId: extension.id,
            // index -1 marks a popup window for the app. tabs.create cannot send
            // it, and GeckoView.framework already passes the value through.
            createProperties: { active: false, index: -1, url },
          });

          // The app loads the page: an extension page only loads once the app
          // has opened the window as an extension popup.
          const window = nativeTab.browser.documentGlobal;
          createdWindows.add(window.docShell.outerWindowID);
          tabTracker.addTabReadyBlocker(nativeTab);

          return convert(window, { populate: true });
        },

        async update(windowId) {
          // There is nothing to move, resize or focus on a phone.
          return convert(findWindow(windowId));
        },

        async remove(windowId) {
          await GeckoViewTabBridge.closeTab({
            window: findWindow(windowId),
            extensionId: extension.id,
          });
        },
      },
    };
  }
};
