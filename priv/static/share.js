// "Copy link" buttons: <button data-copy="https://…">.
for (const button of document.querySelectorAll("button[data-copy]")) {
  button.addEventListener("click", async () => {
    const label = button.textContent;
    try {
      await navigator.clipboard.writeText(button.dataset.copy);
      button.textContent = "Link copied";
    } catch {
      // Clipboard access can be refused; show the link so it can be copied by hand.
      button.textContent = button.dataset.copy;
    }
    setTimeout(() => { button.textContent = label; }, 2500);
  });
}
