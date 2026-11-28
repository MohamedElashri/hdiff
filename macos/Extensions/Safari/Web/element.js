function startElementCapture(type) {
    globalThis.hdiffCancelElement?.();
    const outline = document.createElement("div");
    outline.style.cssText = "position:fixed;pointer-events:none;outline:2px solid #9160cd;z-index:2147483647";
    const hint = document.createElement("div");
    hint.textContent = "Click an element to send it to hdiff · Esc to cancel";
    hint.style.cssText = "position:fixed;top:10px;left:10px;z-index:2147483647;background:#292733;color:#fff;padding:8px 10px;font:13px system-ui;border-radius:5px;pointer-events:none";
    document.documentElement.append(outline, hint);

    const move = event => {
        const bounds = event.target?.getBoundingClientRect?.();
        if (!bounds) return;
        Object.assign(outline.style, {left: bounds.left + "px", top: bounds.top + "px",
                                      width: bounds.width + "px", height: bounds.height + "px"});
    };
    const cleanup = () => {
        outline.remove();
        hint.remove();
        document.removeEventListener("pointermove", move, true);
        document.removeEventListener("click", pick, true);
        document.removeEventListener("keydown", escape, true);
        delete globalThis.hdiffCancelElement;
    };
    const escape = event => { if (event.key === "Escape") cleanup(); };
    const pick = async event => {
        if (!event.target?.outerHTML) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        const element = event.target;
        cleanup();
        let content = element.outerHTML;
        if (type === "style") {
            const computed = getComputedStyle(element);
            const rules = [...computed].map(key => "  " + key + ": " + computed.getPropertyValue(key) + ";");
            content = element.localName + " {\n" + rules.join("\n") + "\n}\n";
        }
        const result = await browser.runtime.sendMessage({
            type,
            content,
            label: (type === "style" ? "Safari Styles · " : "Safari Element · ") + document.title
        });
        if (result?.ok === false) {
            hint.textContent = result.error;
            document.documentElement.append(hint);
            setTimeout(() => hint.remove(), 3500);
        }
    };
    globalThis.hdiffCancelElement = cleanup;
    document.addEventListener("pointermove", move, true);
    document.addEventListener("click", pick, true);
    document.addEventListener("keydown", escape, true);
}
