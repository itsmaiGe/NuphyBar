# Changelog

## 0.5.14 — 2026-12-16

- Hooks now append lifecycle events to a local journal; the menu-bar app is the single writer of task state. Only user requests start tasks, so automation and background suggestion turns no longer light the keyboard.
- Light priority is now waiting > error > complete > working > idle: each finished task shows green for 15 seconds even while other tasks keep running.
- Removed the Claude Code `Interrupt` hook, which Claude Code does not provide; upgrades remove it from existing settings. Codex `Interrupt` is unchanged.
- No NuPhy writes while the Mac sleeps (including dark wakes); fixed repeated wake keypresses on Halo75 Bluetooth; AULA no longer sends the factory-effect report that stalled typing.
- The task snapshot is written with `0600` permissions, transcript paths are no longer recorded, and hook diagnostics are limited to task start and end.

## 0.5.13 — 2026-12-14

- Added experimental Halo75 V2 ANSI QMK support over USB Raw HID and Bluetooth, with a separate source overlay and model-specific recovery documentation.
- Added experimental AULA F99 Pro Bluetooth lighting using temporary stock RGB commands, secure-input/sleep suspension, and bounded retries.
- Added tool-running and outputting protocol states, Codex tool-start/session-end hooks, connection-aware delivery, and exportable local recovery diagnostics.
- Preserved long-running task records, with documented limits for missing termination events and out-of-order turns.
- Renewed active Halo USB states before the firmware timeout while keeping NuPhy Bluetooth delivery change-driven.
- Kept Air60's amber double-pulse and green-breathing previews separate from Halo/AULA effects.
- Included Halo installer tests in firmware checks and checked every shell script in CI.
- Prevented spawned integration processes from retaining diagnostic and transmission file locks.
- Streamlined both READMEs around current keyboard/agent support and updated `SECURITY.md` and `CONTRIBUTING.md` accordingly.
- Replaced full-file diagnostics rewrites with lock-guarded NDJSON append/rotation, background async App recording/export, and CommonCrypto SHA-256.
- Moved state file loading off the main actor with single-fd fingerprint skipping, single-pass reduction, throttled duplicate active-event skipping, and in-memory AULA keepalive checks.
- Fixed A→B→A delivery cache staleness, added PID + start-time exited-process cleanup, added Claude `StopFailure`/`Interrupt` (filtering subagent events) and Codex `Interrupt` with automatic config upgrades, and fixed Hermes path escaping and 2-space YAML indentation.
- Narrowed Bluetooth HID discovery by vendor ID, deduplicated encoded NuPhy BLE frames, sent best-effort idle lighting on app quit, and updated `build_and_run.sh` to build before stopping the running app.

- Increased diagnostics file-lock wait timeout with short backoff to prevent dropped entries under high contention.

Air60 `stable-v7` firmware is unchanged from 0.5.8 / 0.5.9.

## 0.5.9 — 2026-07-15

### App

- Added an Antigravity integration using Google's official global plugin and lifecycle Hooks, with an icon derived from the official macOS app asset.
- Replaced one-second Agent-state polling with macOS system notifications and exact expiration timers; a five-second fallback remains if notification registration fails.
- Replaced repeated HID scanning and per-command device opens with a persistent non-exclusive HID manager driven by connection and removal callbacks.
- Added bounded HID session recovery after report failures and proactive session rebuilding after Mac wake, with automatic replay of the latest Agent state when delivery is ready again.
- Coalesced Agent events that arrive during an in-flight HID report into one immediate follow-up refresh.
- Changed terminal error retention from 15 minutes to about 15 seconds, matching completion behavior.
- Removed unused source and icon assets, simplified state/effect logic, and stripped local symbols from Release binaries.

### Firmware tooling

- Replaced Python `assert`-based candidate checks with verification that remains active under optimized Python execution.
- Added a regression test proving invalid firmware candidates are rejected with `python -O`.

## 0.5.8 — 2026-07-14

### App

- Added the native NuphyBar macOS menu-bar app and compact settings window.
- Added local integrations for Codex, Claude Code, OpenCode, Grok Build, Hermes, and OpenClaw.
- Added multi-session state aggregation with error/waiting, working, complete, and idle priority.
- Added BLE NuPhy device discovery, serialized HID delivery, reconnect recovery, launch at login, Chinese/English UI, and official integration brand assets.
- Removed animation streaming: the Mac now sends only one persistent LED state report when the state changes.

### Firmware

- Added the physically verified Air60 V2 ANSI `stable-v7` minimal patch on NuPhy official v2.1.5.
- Preserved the stock Caps Lock indicator and idle lighting.
- Added local blue working wave, amber waiting double pulse, and green completion breathing effects.
- Added machine-code baseline guards, deterministic patch layout verification, effect tests, and a reproducible builder.
