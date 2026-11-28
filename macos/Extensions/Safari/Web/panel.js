const status = document.getElementById("status");

function report(message) {
    status.hidden = false;
    status.textContent = message;
}

async function activeTab() {
    const [tab] = await browser.tabs.query({active: true, currentWindow: true});
    if (!tab?.id) throw new Error("Open a web page first.");
    return tab.id;
}

document.getElementById("page").addEventListener("click", async () => {
    try {
        const tabId = await activeTab();
        const [capture] = await browser.scripting.executeScript({
            target: {tabId},
            func: () => ({content: (document.doctype ? new XMLSerializer().serializeToString(document.doctype) + "\n" : "") +
                                   document.documentElement.outerHTML,
                           label: "Safari Page · " + document.title})
        });
        const result = await browser.runtime.sendMessage({type: "page", ...capture.result});
        report(result.ok ? "Page source sent to hdiff." : result.error);
    } catch (error) { report(error.message); }
});

for (const type of ["element", "style"]) {
    document.getElementById(type).addEventListener("click", async () => {
        try {
            const tabId = await activeTab();
            await browser.scripting.executeScript({target: {tabId}, func: startElementCapture, args: [type]});
            window.close();
        } catch (error) { report(error.message); }
    });
}
