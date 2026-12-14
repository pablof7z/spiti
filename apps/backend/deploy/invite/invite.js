"use strict";

const fragment = window.location.hash;
let targetUrl = null;
let label = "link";

if (/^#peer\.[A-Za-z0-9_-]{1,2048}$/.test(fragment)) {
  targetUrl = "spiti://invite" + fragment;
  label = "invite";
} else if (/^#pair\.[A-Za-z0-9_-]{1,512}$/.test(fragment)) {
  targetUrl = "spiti://pair" + fragment;
  label = "pairing link";
}

if (targetUrl) {
  const button = document.getElementById("open-invite");
  button.href = targetUrl;
  button.hidden = false;
  const copy = document.getElementById("copy-invite");
  const help = document.getElementById("invite-help");
  copy.hidden = false;
  help.textContent = "Open this " + label + " on a device with Spiti+ installed.";
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(window.location.href);
      help.textContent = "Link copied. Open Spiti+ and tap Paste.";
    } catch {
      help.textContent = "Copy the link from your browser’s address bar, then tap Paste in Spiti+.";
    }
  });
}
