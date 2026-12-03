# Fixture provenance

- `devicectl-list-devices.json`, `devicectl-info-apps.json`: **hand-written, not observed.** On the build host
  (build-host, 2026-10-25) `xcrun devicectl list devices --json-output …` stopped with
  `no such file or directory: /Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl`
  (CoreDevice not installed; installing it asks for an administrator password). The shape follows devicectl's
  `jsonVersion` 2 output (`result.devices[]` with `identifier`, `connectionProperties.tunnelState`,
  `deviceProperties.name`, `hardwareProperties.udid`/`platform`; `result.apps[]` with `bundleIdentifier`, `version`,
  `bundleVersion`). Names, identifiers and UDIDs are fake. Real-phone parsing is unverified until a capture replaces them.
- `fake_devicectl.py`: test stand-in for `xcrun devicectl`, chosen through `DARVIS_DEVICECTL`.
