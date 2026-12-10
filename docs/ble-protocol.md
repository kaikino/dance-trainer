# BLE protocol

Source of truth for the node ⇄ phone interface. Firmware
(`firmware/dance_node/src/ble.cpp`, `dt_protocol.h`) and app (`app/lib/ble/protocol.dart`)
implement exactly this. Bump `PROTOCOL_VERSION` on any wire change.

- Role: node = GATT peripheral, phone = central. One connection per node.
- MTU: request 247. Connection interval: request 15 ms (7.5–30 ms acceptable).
- All multi-byte integers little-endian. Structs are packed (no padding).
- Node clock `t_node_us`: `dt_now_us()`, nRF52 TIMER4 as a free-running 32-bit
  1 MHz counter (`port.cpp`); wraps every ~71.6 min. The app compares node times
  only through the signed u32 difference; `ml/` unwraps them.

## UUIDs

Base: `7d4e XXXX-5a1c-4b8e-9f3a-2c6d8e1f0a00`

| XXXX | Name | Properties |
| --- | --- | --- |
| 0001 | Dance Trainer service | — |
| 0002 | Status | read, notify |
| 0003 | Time sync | write, notify |
| 0004 | Schedule | write |
| 0005 | Control | write |
| 0006 | Step event | notify |
| 0007 | Stream | notify |

Advertised name: `DT-L` or `DT-R` by role.

## Enums

```
step_class: 0 none, 1 in_place, 2 forward, 3 back, 4 side_out, 5 cross (in front), 6 kick, 7 side_in,
            8 forward_out, 9 forward_in, 10 back_out, 11 back_in, 12 cross_behind,
            13 turn_out, 14 turn_in (the foot turns a quarter, away from / towards the other foot;
            scheduled by the app for a step whose foot turns, decided on the node by rules.c rules_turn)
verdict:    0 unjudged, 1 correct, 2 off_beat, 3 wrong_step, 4 missed, 5 extra
mode:       0 idle, 1 capture, 2 dance
role:       0 left, 1 right
haptic:     1 short (timing error), 2 double (wrong step), 3 long (test)
```

## Status (0002) — 10 bytes

| field | type | notes |
| --- | --- | --- |
| protocol_version | u8 | currently 1 |
| role | u8 | |
| fw_version | u16 | major<<8 \| minor |
| battery_pct | u8 | 0–100 |
| mode | u8 | |
| cal_flags | u8 | bit 0 = still pose done (tilt known), bit 1 = slides done and agreeing (toe direction known), bit 2 = still, but gravity is over 20° from calibrated "up" (strap probably moved) |
| cal_phase | u8 | 0 idle, 1 waiting for stillness, 2 waiting for a slide, 3 foot coming back, 4 done, 5 failed: never still (previous calibration kept), 6 failed: slide not seen (tilt only), 7 failed: slides disagree (tilt only) |
| cal_slides | u8 | slides seen in the current or last run |
| cal_spread | u8 | degrees: worst slide from their mean, last run |

Notified every 2 s and within 100 ms of any calibration change. A result stays
in `cal_phase` until the next run. Older firmware sent 6 or 7 bytes; the app
treats missing fields as "unknown".

## Time sync (0003)

Phone writes 4 bytes: `t_app_ms u32`.
Node notifies 8 bytes immediately: `t_app_ms u32, t_node_us u32`.

Phone computes `offset = t_node_us − (t_app_ms_send + rtt/2) × 1000`. Repeat 8×,
keep the sample with the smallest round trip. The app syncs each node when a
session starts and when a node reconnects; there is no periodic re-sync.

## Schedule (0004) — chunked write

Phone writes one or more chunks. First byte of every chunk is `flags`:
bit 0 = header chunk, bit 1 = last chunk.

Header chunk (7 bytes):

| field | type |
| --- | --- |
| flags | u8 (bit0 set) |
| preset_id | u16 |
| bpm_x10 | u16 |
| n_steps | u16 |

Step chunk: `flags u8`, then N × 3 bytes `(beat_x100 u16, step_class u8)` for
the steps meant for *this* node (the app filters by foot). `step_class` bit 7
(`0x80`, DT_SCHED_TOUCH) marks a touch (preset `"weight": false`): the node
judges it like any step when a strike is matched to it, but never reports it
missed, since a touch barely registers as a landing. The node accepts up
to 80 steps per chunk, but the app sends 6 (19 bytes) so each write fits one
27-byte link-layer packet: multi-packet writes dropped the link on our tablet.
Node replaces its schedule when the header arrives and acknowledges nothing;
app reads Status.mode to confirm it is idle before writing.

## Control (0005)

| cmd | args | meaning |
| --- | --- | --- |
| 1 start | `mode u8, t0_node_us u32` | beat 1 is at `t0_node_us`; mode 1 capture or 2 dance |
| 2 stop | — | back to idle |
| 3 calibrate | — | starts a calibration run in the background; follow it in Status `cal_phase`. Stored in flash |
| 4 buzz_test | `pattern u8` | fires a haptic pattern |
| 5 set_threshold | `conf u8` | the wrong-step threshold: P(expected step) × 255 for a probabilistic classifier (default 26 = 0.10), or the call's confidence for the rule classifier (default 160) |
| 6 set_window | `ms u16` | timing tolerance ± ms; default 150 (300 ms in all). The app sends its own value (`judgeWindowMs`, also 150) when a session begins |
| 7 selftest | — | runs the model on stored windows, prints to serial |
| 8 cal_cancel | — | stops a calibration run and restores the previous calibration |

## Step event (0006) — 12 bytes, notify

| field | type | notes |
| --- | --- | --- |
| seq | u16 | per-session counter |
| t_strike_node_us | u32 | the detector's strike time: the window's anchor (recordings cut their windows around it) |
| step_class | u8 | model output; in dance mode with a probabilistic classifier (XGBoost, CNN), its own top call, not limited to the routine |
| confidence | u8 | 0–255: the call's confidence; for a judged step with a probabilistic classifier, P(expected step) × 255 — the step is wrong under the threshold (default 26 = 0.10); the rule classifier: wrong only when the call differs with confidence ≥ 160 |
| expected_class | u8 | 0 if none scheduled |
| timing_err_ms | i16 | landing − expected, where the landing is the first contact the classifier finds in the window (typically ~150 ms before the strike time, which sits on the landing's last after-shock); 0 if none scheduled |
| verdict | u8 | 0 in capture mode |

Missed steps are sent with `step_class = 0`, `t_strike_node_us` = expected time.

## Stream (0007) — 74 bytes, notify every 100 ms

| field | type |
| --- | --- |
| t0_node_us | u32 |
| 5 × sample | 14 bytes each |

Sample: `qw, qx, qy, qz i16` (×1/16384), `ax, ay, az i16` (mg).

In idle and dance mode: every 2nd IMU sample (52 Hz, ~19.2 ms apart); `ax..az` are in the
**foot frame**: leveled, heading removed so +x = toe direction, gravity removed,
and y mirrored on the **right** node so +y = outward on both feet.

In capture mode the node streams every sample, 104 Hz (the IMU ODR, ~9.6 ms
apart): `ax..az` are in the
**calibrated sensor frame** (after the calibration rotation: +z = up at the
still pose, +x = toe from the slide-forward gesture; gravity included; not
mirrored), and a second
notify per batch carries `gx, gy, gz` (dps × 10) in the `ax..az` slots with
`qw = 0x7FFF` marking it as a gyro packet. The app stores both; `ml/` rebuilds
the foot frame from them with the same math as the firmware.

## Frames

| Frame | Definition | Where |
| --- | --- | --- |
| raw sensor | IMU axes as mounted | inside `imu` only |
| aligned sensor | raw rotated so gravity at the calibration pose is +z | capture stream, model channels 0–5 |
| world | aligned sensor rotated by the Madgwick quaternion | intermediate |
| foot | world with yaw removed (+x = toe), gravity removed, y mirrored on the right node (+y = outward on both feet) | dance stream, model channels 6–8, rule classifier |
