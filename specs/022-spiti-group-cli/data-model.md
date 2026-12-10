# Data model

A CLI group uses the existing group UUID, roster and endpoint key. A private directory selected by the BLAKE3 hash of its trimmed name contains the unchanged SQLite checkpoint format and a process lock. The name comparison is case-sensitive.

An invitation associates a trimmed recipient label with an existing group invite token. Its retry record is local to the issuing peer and commits atomically with the roster update. Revoking the invited endpoint invalidates that link and prevents a retry from recreating access. A different recipient label represents a separate invitation.

Hosting holds an exclusive process lock until the endpoint shuts down. SQLite retains the identity so it can be hosted again after a restart.
