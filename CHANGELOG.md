# Changelog

## 0.1.0 (2026-12-24)

First release.

- `ResumeSalvage`: downloads on a `URLSession` with size and SHA-256 verification, pause, cancel and a work folder that carries unfinished downloads across launches.
- Refused resume: the head of the partial file is cloned before the resume starts, the tail is asked for through a fresh link with `Range` and `If-Range`, and appended only on a 206 for the same entity tag at the same offset.
- `FaultServer`: a loopback HTTP server for tests that drops, stalls, corrupts, shortens or lengthens a body, answers any status and signs links that expire.
- `salvage-demo`: the expired-link case end to end, on a foreground or a background session.
