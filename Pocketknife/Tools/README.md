One folder per tool, each with its own logic + view:

- `OCR/` Grab Text · `PinToScreen/` · `ScreenRuler/` · `ColorPicker/` · `QRScanner/` (Scan QR, Join via QR) · `CameraMirror/`
- `WiFi/` Wi-Fi Password + QR
- `CleanKeyboard/` keyboard lock + cleaning session (shared with Clean Screen) · `CleanScreen/`
- `KeepAwake/` · `LidAwake/` · `SystemMonitor/` · `BatteryHealth/`

To add a tool: add a case to `Core/ToolID.swift`, a folder here, and a branch in `ToolRunner.perform`.
