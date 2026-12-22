// The install command's copy button, as on haskell-miso.org: shown where
// the clipboard can be written, and "Copied" for a moment after a click.
for (const box of document.querySelectorAll(".install-box")) {
  const button = box.querySelector(".copy");
  if (!button || !navigator.clipboard) continue;
  box.classList.add("can-copy");
  let timer;
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(button.dataset.copy);
    } catch {
      return;
    }
    box.classList.add("copied");
    clearTimeout(timer);
    timer = setTimeout(() => box.classList.remove("copied"), 1600);
  });
}
