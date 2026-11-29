// Firefox exposes promises through browser; current Chromium exposes them through chrome.
const extension = globalThis.browser ?? globalThis.chrome;

extension.runtime.onInstalled.addListener(() => {
    extension.contextMenus.create({id: "selection", title: "Compare selection in hdiff", contexts: ["selection"]});
    extension.contextMenus.create({id: "page", title: "Compare page HTML in hdiff", contexts: ["page"]});
});

extension.contextMenus.onClicked.addListener(async (item, tab) => {
    if (typeof tab?.id !== "number" || tab.id < 0 || !["selection", "page"].includes(item.menuItemId)) return;
    try {
        const text = item.menuItemId === "selection"
            ? item.selectionText
            : (await extension.scripting.executeScript({
                target: {tabId: tab.id},
                func: () => document.documentElement.outerHTML,
            }))[0]?.result;
        if (typeof text !== "string" || new TextEncoder().encode(text).length > 8 * 1024 * 1024) {
            throw new Error("The capture must be at most 8 MiB.");
        }
        const result = await extension.runtime.sendNativeMessage("dev.hdiff.capture", {
            name: (tab.title || "Browser Capture").slice(0, 150),
            text,
        });
        if (!result.ok) throw new Error(result.error);
    } catch (error) {
        console.error("hdiff capture failed", error);
    }
});
