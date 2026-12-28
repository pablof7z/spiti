"use strict";

function resolveSpitiInviteTarget(locationObj) {
  const pathname = locationObj.pathname || "";
  const search = locationObj.search || "";
  const fragment = locationObj.hash || "";

  if (search !== "") {
    return null;
  }
  if (pathname === "/invite" && /^#peer\.[A-Za-z0-9_-]{1,2048}$/.test(fragment)) {
    return { targetUrl: "spiti://invite" + fragment, label: "invite" };
  }
  if (pathname === "/pair" && /^#pair\.[A-Za-z0-9_-]{1,512}$/.test(fragment)) {
    return { targetUrl: "spiti://pair" + fragment, label: "pairing link" };
  }
  return null;
}

if (typeof window !== "undefined" && typeof document !== "undefined") {
  const resolved = resolveSpitiInviteTarget(window.location);
  if (resolved) {
    const { targetUrl, label } = resolved;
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
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = { resolveSpitiInviteTarget };
}
