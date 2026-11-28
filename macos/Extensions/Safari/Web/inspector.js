document.getElementById("send").addEventListener("click", async () => {
    const output = document.getElementById("response");
    const expression = document.getElementById("expression").value.trim();
    if (!expression) { output.textContent = "Enter a JavaScript expression."; return; }
    try {
        const [result, error] = await browser.devtools.inspectedWindow.eval(expression);
        if (error) throw new Error(error.description || "The expression could not be evaluated.");
        const reply = await browser.runtime.sendMessage({type: "console",
            content: JSON.stringify(result, null, 2) ?? String(result), label: "Safari JavaScript Result"});
        output.textContent = reply.ok ? "Result sent to hdiff." : reply.error;
    } catch (error) { output.textContent = error.message; }
});
