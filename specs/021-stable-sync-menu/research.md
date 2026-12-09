# Research

## Decision

Compare the next status to the current status before assigning the coordinator's published value. Apply the same rule to successful rounds, retryable failures, and approval failures.

## Rationale

Instruments attached to Spiti+ on a physical iPhone and recorded bursts about one second apart. Symbolication against the matching binary UUID identified the successful-poll status setter feeding Combine's observable-object publisher. The same bursts reevaluated the app root and native toolbar menu. The trace measured SwiftUI work. The user observed the visible flicker.

## Alternatives considered

Deduplicating one subscriber would still leave the coordinator's other observers receiving redundant change notifications. Slower polling would delay remote changes and leave the invalidations in place. Both add cost without correcting the redundant publication at its source.
