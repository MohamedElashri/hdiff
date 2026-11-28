async function sendCapture(message) {
    try {
        return await browser.runtime.sendNativeMessage("org.hdiff.app", message);
    } catch (error) {
        return {ok: false, error: error.message};
    }
}

browser.runtime.onMessage.addListener(sendCapture);

browser.runtime.onInstalled.addListener(() => {
    browser.contextMenus.create({id: "hdiff-selection", title: "Compare Selection in hdiff", contexts: ["selection"]});
    browser.contextMenus.create({id: "hdiff-source", title: "Compare Page Source in hdiff", contexts: ["page"]});
});

browser.contextMenus.onClicked.addListener(async (info, tab) => {
    if (info.menuItemId === "hdiff-selection" && info.selectionText) {
        const result = await sendCapture({type: "selection", content: info.selectionText, label: "Safari Selection"});
        if (!result?.ok) console.error(result?.error);
    } else if (info.menuItemId === "hdiff-source" && tab?.id != null) {
        try {
            const [capture] = await browser.scripting.executeScript({
                target: {tabId: tab.id},
                func: () => ({
                    content: (document.doctype ? new XMLSerializer().serializeToString(document.doctype) + "\n" : "") +
                             document.documentElement.outerHTML,
                    label: "Safari Page · " + document.title
                })
            });
            const result = await sendCapture({type: "page", ...capture.result});
            if (!result?.ok) console.error(result?.error);
        } catch (error) {
            console.error(error.message);
        }
    }
});
