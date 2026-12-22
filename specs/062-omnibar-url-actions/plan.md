# Implementation plan

Replace path-layer scheme lists with lexical absolute-URI recognition. Export the Rust path classifier to Swift through NotesPeer. Use the same scheme syntax in Android's standalone JVM domain and exercise cross-platform examples. Syntactic recognition stays separate from the shared opening policy exported by NotesPeer. The platform adapters dispatch only when that policy accepts the URI.

Replace the plugin URL callback with a side-effect-free resolution that yields the existing opaque pane descriptor, action label, and default disposition. TTS29's shared route parser distinguishes an item, app route, and invalid input. App builds without the embedded player use platform handoff.

WorkspaceNavigator resolves a presented URL once to an in-app web destination, plugin pane, system handoff, or invalid result. It applies the existing layout and surface rules. The launcher resolves one typed input per refresh and projects the available actions into its existing native result rows. Activation verifies the current query, selection, and URL destination. System open returns acceptance to the launcher so failed handoff can retain the input. Copy uses the system pasteboard. Existing web pane and TTS29 player own their downstream rendering and state.

Household control and privacy are satisfied by explicit activation and no navigation during inspection. No command, storage, authority, or sync model is added. Verify with synthetic URLs and data through the real omnibar.
