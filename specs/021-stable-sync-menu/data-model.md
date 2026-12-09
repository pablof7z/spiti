# Data Model

The workspace sync coordinator owns a transient, equatable status.

| Status | Meaning |
| --- | --- |
| `localOnly` | Sharing is disabled. |
| `waiting` | Sharing is enabled and sync is unconfirmed or changes are pending. |
| `synced` | A successful sync round left zero pending changes. |
| `approvalRequired` | Sync stopped after the peer layer required approval. |

Initialization sets the starting status. Each completed outcome may transition to another status. Repeated outcomes with the same status produce zero additional status notifications. The workspace store continues to own notes, pending paths, and remote reloads.
