const copyButton = document.querySelector("#copy");
const commands = document.querySelector("#commands");
const message = document.querySelector("#copy-status");
const downloadHelp = document.querySelector("#download-help");
const preview = document.querySelector("#preview");
const installer = document.querySelector("#download-for-mac").href;
document.querySelector("#filename").textContent = installer.split("/").pop();
document.querySelector("#retry").href = installer;

copyButton.hidden = false;
copyButton.addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(commands.textContent);
    copyButton.querySelector("use").setAttribute("href", "#check");
    copyButton.querySelector("span").textContent = "Copied";
    message.textContent = "Paste into Terminal with ⌘V, then press Return.";
  } catch {
    copyButton.querySelector("use").setAttribute("href", "#copy-icon");
    copyButton.querySelector("span").textContent = "Copy commands";
    const selection = window.getSelection();
    selection.selectAllChildren(commands);
    message.textContent = "Commands selected. Press ⌘C to copy them.";
  }
});

function openQuestion() {
  const question = document.getElementById(location.hash.slice(1));
  if (question instanceof HTMLDetailsElement) {
    question.open = true;
    question.scrollIntoView({ block: "center" });
  }
}

for (const link of document.querySelectorAll('a[href^="#"]')) {
  link.addEventListener("click", () => {
    link.closest("dialog")?.close();
    if (link.hash === location.hash) openQuestion();
  });
}
window.addEventListener("hashchange", openQuestion);
openQuestion();

function plainClick(event) {
  return !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey && event.button === 0;
}

for (const link of document.querySelectorAll("[data-download]")) {
  link.href = installer;
  link.addEventListener("click", (event) => {
    // Keep the original GitHub attachment link usable without JavaScript.
    if (!plainClick(event) || !downloadHelp.showModal) return;
    downloadHelp.showModal();
  });
}

document.querySelector(".preview").addEventListener("click", (event) => {
  if (!plainClick(event) || !preview.showModal) return;
  event.preventDefault();
  preview.showModal();
});

for (const dialog of document.querySelectorAll("dialog")) {
  dialog.addEventListener("click", (event) => {
    if (event.target !== dialog) return;
    const box = dialog.getBoundingClientRect();
    if (event.clientX < box.left || event.clientX > box.right ||
        event.clientY < box.top || event.clientY > box.bottom) dialog.close();
  });
}
