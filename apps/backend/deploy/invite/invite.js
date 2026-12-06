"use strict";

const fragment = window.location.hash;
if (/^#peer\.[A-Za-z0-9_-]{1,2048}$/.test(fragment)) {
  const button = document.getElementById("open-invite");
  button.href = "household-notes://invite" + fragment;
  button.hidden = false;
  const copy = document.getElementById("copy-invite");
  const help = document.getElementById("invite-help");
  copy.hidden = false;
  help.textContent = "Open this invite on an iPhone with Household Notes installed.";
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(window.location.href);
      help.textContent = "Invite copied. Open Household Notes and tap Paste.";
    } catch {
      help.textContent = "Copy the link from your browser’s address bar, then tap Paste in Household Notes.";
    }
  });
}
