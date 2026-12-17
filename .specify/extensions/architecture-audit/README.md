# Architecture & SRP Audit (`architecture-audit`)

Mandatory, fail-closed Spec Kit hooks (`after_plan`, `after_implement`, `after_converge`) that spawn a **fresh, zero-context hostile principal engineer** to block:

1. Hardcoded exceptions / special-case lists outside the single owning boundary layer.
2. SRP / layer leaks (internal IDs in user/agent interfaces, system metadata in user content, binary blobs through text/CRDT layers, duplicate app launches instead of IPC).
3. Dual paths / legacy shims / workarounds bolted onto obsolete models.
4. Wrong ownership (neighboring system policies leaking into this layer).
5. YAGNI built from illustrative examples.
