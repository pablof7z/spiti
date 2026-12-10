# Implementation Plan: Spiti group CLI

**Branch**: `master` | **Spec**: [spec.md](spec.md)

## Summary

Ship a `spiti` binary with group creation, invitation issuance and hosting. Use the existing notes peer and the standard iPhone handoff URL.

## Technical Context

Rust 1.96 and Cargo, with existing Tokio, Iroh, SQLite and BLAKE3 dependencies. The CLI targets macOS and Linux. Each named group has a private checkpoint database. Offline commands create local state and return results without contacting a relay. Hosting has a bounded initial relay wait. Validation uses Cargo integration tests, a disposable peer enrolling over Iroh, and a Mac login agent for the requested live group.

## Constitution Check

The operator selects the group and recipient at each write. Existing peer authorization determines who can enroll and read. The link leaves the CLI through stdout and is kept out of diagnostics. A private directory, exclusive process lock and atomic invite checkpoint protect credentials and retries. The operator can stop hosting or revoke an invited peer through existing group membership controls. A disposable peer exercises the same enrollment path as the iPhone. The design passes these checks before and after Phase 1.

## Project Structure

- `apps/backend/src/bin/spiti.rs` owns the command grammar, state location and hosting lifetime.
- `crates/notes-peer/src/` owns membership, invitation retry records and relay readiness.
- `apps/backend/tests/spiti_groups.rs` exercises the binary and enrollment.
- This directory holds the research, data model, command contract, quickstart and tasks.

## Complexity Tracking

No exceptions.
