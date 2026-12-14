# Security policy

## Supported version

Security fixes are applied to the latest NuphyBar Release.

## Reporting

Do not post private Agent configuration, local paths, session identifiers, or crash logs containing personal data in a public issue. Contact the maintainer through [X](https://x.com/Samoye) first and provide only the minimum reproduction details.

## Data boundary

NuphyBar is local-only:

- it does not read or store keystrokes;
- it does not send prompts or responses to another service;
- Agent hooks record only provider, coarse lifecycle status, local session identifier, timestamp, and (when available) the owning Agent process PID and start time for stale-session cleanup;
- the app sends state-only HID output reports to a locally connected compatible keyboard (2-byte LED reports for NuPhy BLE, checksummed 32-byte Raw HID reports for Halo75 USB, or temporary 20-byte real-time color commands for AULA F99 Pro BLE);
- no analytics or telemetry service is bundled.

macOS labels the required HID capability as Input Monitoring even though NuphyBar only writes output reports. Permission can be removed at any time in System Settings → Privacy & Security → Input Monitoring.

## Firmware safety

Firmware is hardware-specific. Air60 V2 ANSI (`stable-v7`) and Halo75 V2 ANSI QMK (experimental source overlay) use separate images that must never be swapped across models or layouts; AULA F99 Pro uses stock firmware. Confirm the exact model, export VIA configuration, keep the official recovery image, verify SHA-256, and use a stable USB connection before flashing.

The Air60 V2 builder rejects an unexpected official baseline and the verifier rejects any change outside the audited call site and appended hook. Never disable these checks to make a new firmware version build.
