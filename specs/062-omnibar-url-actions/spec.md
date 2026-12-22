# Omnibar URL actions

A household member who has a URL can paste or type it into Spiti+'s omnibar, see the available actions, and press Return to run the primary action.

- A valid HTTP(S) URL offers **Open in Spiti+ Browser**, **Open Externally**, and **Copy Link** in that order. The first opens the existing browser pane.
- An item URL claimed by an available plugin offers its pane action first, with system open and copy as alternatives. Each TTS29 tab opens and retains its own item ID, and TTS29 supplies the player, attachments, playback, and queue.
- Another eligible absolute URL offers **Open with System** and **Copy Link**. If the system declines, the omnibar keeps the input and shows feedback.
- Opening and copying require explicit activation. An invalid or disallowed URL cannot open or create a note. Explicit command mode and existing relative-note and ambiguous bare-host search behavior take precedence in their respective contexts.
- URLs in notes and the omnibar resolve through one router. Existing surface-specific tab placement and note-link modifier behavior apply.
- No URL is fetched, stored as omnibar history, or launched while typing. The system receives the selected URL only on explicit dispatch.
