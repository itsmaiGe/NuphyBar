<p align="center">
  <img src="Design/NuphyBarAppIcon.svg" width="128" height="128" alt="NuphyBar logo">
</p>

<h1 align="center">NuphyBar</h1>

<p align="center">Local AI agent status on compatible keyboard lighting.</p>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="https://github.com/itsmaiGe/NuphyBar/releases">Releases</a> ·
  <a href="https://x.com/Samoye">Maige on X</a>
</p>

NuphyBar is a native macOS menu-bar app that aggregates local AI agent lifecycle events and reflects working, waiting, completion, and error states on compatible keyboards. NuPhy keyboards render animations in firmware; the AULA F99 Pro displays temporary solid colors using its stock firmware.

It runs locally only: it does not read keystrokes, store prompts or responses, upload data, or include analytics.

> [!NOTE]
> The [latest release (`v0.5.13`)](https://github.com/itsmaiGe/NuphyBar/releases/latest) includes the macOS app (Air60, plus experimental Halo75 and AULA support) and the Air60 `stable-v7` firmware. Halo75 firmware is built separately from [`firmware/halo75-v2-ansi`](firmware/halo75-v2-ansi/README.md).

## Supported keyboards

| Exact model | Connection | Firmware | Lighting area | Status |
|---|---|---|---|---|
| NuPhy Air60 V2 ANSI | Bluetooth Low Energy | NuphyBar `stable-v7` | Five right-side LEDs | Released |
| NuPhy Halo75 V2 ANSI **QMK** | USB Raw HID | Halo75 overlay | Five upper-left LEDs | Experimental |
| NuPhy Halo75 V2 ANSI **QMK** | Bluetooth Low Energy | Halo75 overlay | Five upper-left LEDs | Experimental |
| AULA F99 Pro (`AULA-F99Pro 5.0`) | Bluetooth Low Energy | Stock firmware | Full key backlight | Experimental |

> [!IMPORTANT]
> Firmware is specific to the exact model and ANSI layout. **Never flash an Air60 image onto a Halo, another Air size, or an ISO keyboard.** NuPhy IO and QMK use different firmware stacks. AULA uses stock firmware and does not need flashing.

Air75 V2, Air96 V2, other Halo sizes, Gem80, Air/Halo V1, HE, and NuPhy IO keyboards are not supported. 2.4 GHz receivers are not supported; Air60 and AULA are Bluetooth-only. When multiple compatible keyboards are connected, NuphyBar drives one in this priority order: **Halo USB → Halo Bluetooth → Air60 Bluetooth → AULA Bluetooth**. Bluetooth device names alone do not verify that custom NuPhy firmware is installed.

## Get started

Requirements: **macOS 14 or later** (the supplied packaging workflow targets **Apple Silicon**).

1. Download the DMG from the [latest release](https://github.com/itsmaiGe/NuphyBar/releases/latest), or [build from source](#build-from-source).
2. Place `NuphyBar.app` in Applications. Builds use ad-hoc signing (not notarized); if macOS blocks first launch, approve it via **Open** and **System Settings → Privacy & Security**.
3. Grant **Input Monitoring** when prompted and reopen the app. macOS requires this for HID writes; NuphyBar does not read keystrokes.
4. Connect a supported keyboard. NuPhy models need [matching firmware](#keyboard-firmware); AULA uses stock firmware.
5. Check the detected model and connection status in the **Keyboard** tab.
6. Enable integrations in the **Agent** tab. Existing Codex and Claude Code hook configs are upgraded automatically on launch, and new or updated Codex hooks must still be reviewed and trusted in Codex (`/hooks`) before starting a task.

## Lighting states

| State | Air60 Bluetooth | Halo75 Bluetooth | Halo75 USB | AULA Bluetooth |
|---|---|---|---|---|
| Idle | Stock effect | Stock effect | Stock effect | Stock effect |
| Working / thinking | Blue wave | Slow red breathing | Slow red breathing | Solid red |
| Tool running | Blue wave | Slow red breathing | Solid red | Solid red |
| Outputting | Blue wave | Slow red breathing | Slow yellow breathing | Solid yellow |
| Waiting for approval | Amber double pulse | Fast blue breathing | Fast blue breathing | Solid blue |
| Complete | Green breathing | Solid green | Solid green | Solid green |
| Error | Amber double pulse | Fast blue breathing | Fast red flashing | Solid red |

Actual triggers depend on the events exposed by each agent; standard Codex hooks do not emit streaming text deltas, so **outputting** is available through the protocol and CLI but is not inferred from tool completion.

A task starts when you submit a request and ends when the agent reports that it stopped, finished or failed. Every finished task shows complete (or error) for about 15 seconds, even while other tasks keep working, because that task is what needs your attention. A new request ends that light at once, so the keyboard shows the work you just started. Priority is `waiting > error > complete > tool running > outputting > working > idle`. Turns you did not request, such as Codex scheduled automations, do not light the keyboard.

## Supported agents

| Agent | Configuration path |
|---|---|
| Codex | `~/.codex/hooks.json` |
| Claude Code | `~/.claude/settings.json` |
| Antigravity | `~/.gemini/config/plugins/nuphybar` |
| OpenCode | `~/.config/opencode/plugins/nuphybar.js` |
| Grok Build | `~/.grok/hooks/nuphybar.json` |
| Hermes | `~/.hermes/plugins/nuphybar` (`~/.hermes/config.yaml`) |
| OpenClaw | `~/.openclaw/hooks/nuphybar` |

Installers preserve unrelated settings and refuse to overwrite unmarked files with the same name.

## How it works and known limits

Agent hooks append one lifecycle event to a local journal, the menu-bar app turns the events into tasks, and the selected keyboard receives state commands only (no animation frames are streamed; NuPhy animations run in firmware and AULA shows stock solid colors). On app quit, NuphyBar sends a best-effort idle state to NuPhy keyboards to restore stock lighting; AULA keyboards return to their stock effect on their own once NuphyBar stops sending colors.

Active tasks have no fixed timeout so long jobs stay lit. When an owning agent process exits, NuphyBar ends its tasks automatically; if the process remains running without emitting a closing or interrupt event (for example after Esc in Claude Code), the light stays active until your next request in that session or until the agent exits.

**Keyboard → Recovery Diagnostics → Export** saves a bounded local diagnostic journal with hashed session identifiers and no prompt or transcript content. Physical validation progress for experimental keyboards is tracked in [Halo recovery validation](docs/recovery-validation.md) and [AULA validation](docs/aula-recovery-validation.md).

## Build from source

Requires **Swift 6.1 or later** and a matching macOS SDK:

```bash
git clone https://github.com/itsmaiGe/NuphyBar.git
cd NuphyBar
swift test
swift build -c release
./firmware/air60-v2/test.sh
./firmware/halo75-v2-ansi/test.sh
./script/package_release.sh
```

`./script/package_release.sh` writes an arm64 `.dmg` under `dist/`. Use `./script/build_app.sh` to build the app bundle only, or `./script/build_and_run.sh` to build, install to `~/Applications`, and launch locally. See [CONTRIBUTING.md](CONTRIBUTING.md) for SDK and development notes.

## Keyboard firmware

- **Air60 V2 ANSI:** [`firmware/air60-v2`](firmware/air60-v2/README.md) (`stable-v7`, SHA-256 `c573c7939a53994b50f29313744f27f9af30b90cd064f13fc019f87710b89ac0`).
- **Halo75 V2 ANSI QMK:** [`firmware/halo75-v2-ansi`](firmware/halo75-v2-ansi/README.md) (output `NuphyBar-Halo75-V2-ANSI.bin`; never substitute the Air60 image).
- **AULA F99 Pro:** Stock firmware; no flashing required.

Before flashing any NuPhy keyboard, confirm the exact model and ANSI layout, export your VIA keymap, keep the matching official recovery image, and verify hashes. Building does not flash anything. See the [English](docs/AI_FIRMWARE_GUIDE.en.md) / [Chinese](docs/AI_FIRMWARE_GUIDE.zh-CN.md) firmware guides and [NuPhy's update instructions](https://nuphy.com/pages/update-instructions).

## Contributing and license

See [CONTRIBUTING.md](CONTRIBUTING.md) for checks and the hardware evidence required for new keyboard ports.

App code, scripts, and documentation use [MIT](LICENSE); QMK/NuPhy-derived firmware uses [GPL-2.0-or-later](firmware/LICENSE-GPL-2.0-or-later.md). Brand assets remain with their owners ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). Security and privacy details are in [SECURITY.md](SECURITY.md).

NuphyBar is an independent community project, unaffiliated with NuPhy, AULA, OpenAI, Anthropic, or other agent vendors.
