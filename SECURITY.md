# Security policy

## Supported version

Security fixes are applied to the latest NuphyBar Release.

## Reporting

Do not post private Agent configuration, local paths, session identifiers, or crash logs containing personal data in a public issue. Contact the maintainer through [X](https://x.com/Samoye) first and provide only the minimum reproduction details.

## Data boundary

NuphyBar is local-only:

- it does not read or store keystrokes;
- it does not send prompts or responses to another service;
- Agent hooks record provider, coarse lifecycle status, local session and turn identifiers, timestamps, the owning process identity, and Claude's local transcript path;
- fallback reconciliation extracts only lifecycle and request-chain metadata, never prompt, response, tool content, or API-error details; Codex reads a bounded tail, while Claude recovers the current task across bounded pages of one unchanged file version; missing or unknown evidence cannot end a task;
- Research Pilot PI monitoring reads its authenticated loopback API and keeps only runtime identifiers, process identity and coarse activity flags; connection credentials and prompt or approval text are not persisted by NuphyBar;
- the app sends a two-byte HID output report to a locally connected NuPhy BLE keyboard;
- no analytics or telemetry service is bundled.

macOS labels the required HID capability as Input Monitoring even though NuphyBar only writes an output report. Permission can be removed at any time in System Settings → Privacy & Security → Input Monitoring.

## Firmware safety

Firmware is hardware-specific. The current binary supports only NuPhy Air60 V2 ANSI. Confirm the exact model, export VIA configuration, keep the official recovery image, verify SHA-256, and use a stable USB connection before flashing.

The Air60 V2 builder rejects an unexpected official baseline and the verifier rejects any change outside the audited call site and appended hook. Never disable these checks to make a new firmware version build.
