# MixCam Control WS v0.2 — Draft Extensions (camera.control & camera.cue)

> **Status:** Draft (kept separate from frozen `mixcam-control-v0.1` Draft 2020-12 schema so current clients stay 100% compatible).

## 1. `camera.control` (Director → Mobile Camera)
Allows the MixStudio Context Control Wheel to adjust real camera parameters on Android (`Camera2`) and iOS (`AVCaptureDevice`) or remote PTZ cameras:

```json
{
  "type": "camera.control",
  "payload": {
    "slot": 1,
    "param": "zoom",
    "value": 2.4,
    "unit": "x"
  }
}
```
Supported `param` values: `zoom`, `focus`, `iso`, `ev`, `wb`, `ptz_pan`, `ptz_tilt`.

## 2. `camera.cue` (Director → Operator Intercom Banner)
Sends a short high-contrast visual instruction displayed over the smartphone's `OLED Lock-Mode` screen (auto-dismiss after `duration_ms`):

```json
{
  "type": "camera.cue",
  "payload": {
    "slot": 2,
    "text": "На мяч",
    "severity": "info",
    "duration_ms": 4000
  }
}
```
Preset quick texts: `Шире`, `Крупнее`, `На мяч`, `Горизонт`.
