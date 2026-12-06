"""judge.c timing: a step is not reported missed before its strike can arrive, and a
step already reported missed is not matched afterwards; a step is timed from the
landing the classifier found, not the detector's anchor; a touch (DT_SCHED_TOUCH)
is judged when struck and never reported missed.

Compiles firmware/dance_node/src/judge.c for the host against stub FreeRTOS headers
(the test includes judge.c to reach its static functions), then drives it with the
strike times and detection latency the firmware has: the strike detector emits each
window exactly WIN_POST samples after the landing (checked on simulated routines
from both simulators here too).
"""
import ctypes
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "ml"))

from dt import node  # noqa: E402
from dt.protocol import StepClass  # noqa: E402
import realsim  # noqa: E402

SRC = ROOT / "firmware/dance_node/src"
CORRECT, OFF_BEAT, WRONG, MISSED, EXTRA = 1, 2, 3, 4, 5

STUBS = {
    "FreeRTOS.h": "#pragma once\n#include <stdint.h>\ntypedef void *QueueHandle_t;\n#define pdTRUE 1\n"
                  "#define pdMS_TO_TICKS(x) (x)\n",
    "task.h": "#pragma once\n",
    "queue.h": "#pragma once\nint xQueueSend(QueueHandle_t q, const void *item, uint32_t ticks);\n"
               "int xQueueReceive(QueueHandle_t q, void *item, uint32_t ticks);\n",
    "harness.c": r'''
#include "judge.c"
QueueHandle_t window_q = (void *)1, haptic_q = (void *)2, event_q = (void *)3;
dt_step_event_t ev[512]; int n_ev = 0;
uint32_t now_us = 0; uint8_t next_cls = 0, next_conf = 0;
int xQueueSend(QueueHandle_t q, const void *item, uint32_t t) {
    if (q == event_q && n_ev < 512) memcpy(&ev[n_ev++], item, sizeof(dt_step_event_t));
    return 1; }
int xQueueReceive(QueueHandle_t q, void *item, uint32_t t) { return 0; }
uint32_t dt_now_us(void) { return now_us; }
void dt_log(char level, const char *tag, const char *fmt, ...) {}
uint16_t last_vocab; int16_t next_landing = WIN_PRE_SAMPLES;
float next_probs[DT_CLASS_COUNT]; int have_probs = 0;
dt_step_class_t classify(const step_window_t *w, uint16_t vocab, uint8_t *c, int16_t *landing, float *probs) {
    last_vocab = vocab; *c = next_conf; if (landing) *landing = next_landing;
    if (probs) { if (have_probs) memcpy(probs, next_probs, sizeof next_probs); else probs[0] = -1.0f; }
    return next_cls; }
void h_landing(int16_t i) { next_landing = i; }
void h_probs(const float *p) { have_probs = p != 0; if (p) memcpy(next_probs, p, sizeof next_probs); }
int h_p_threshold(void) { return P_THRESHOLD_DEFAULT; }
void h_schedule(int n, const uint16_t *beat_x100, const uint8_t *cls, uint16_t bpm_x10, uint32_t t0) {
    dt_sched_header_t h = {0}; h.bpm_x10 = bpm_x10; h.n_steps = n;
    judge_init(); judge_schedule_begin(&h);
    for (int i = 0; i < n; i++) { dt_sched_step_t s = { beat_x100[i], cls[i] }; judge_schedule_add(&s, 1); }
    judge_start(DT_MODE_DANCE, t0); }
void h_tick(uint32_t now) { now_us = now; check_missed(); }
void h_strike(uint32_t now, uint32_t t_strike, uint8_t cls, uint8_t conf) {
    now_us = now; static step_window_t w; w.t_strike_us = t_strike; next_cls = cls; next_conf = conf;
    judge_step(&w); }
int h_latency_ms(void) { return DETECT_LATENCY_MS; }
''',
}


def build():
    d = Path(tempfile.mkdtemp())
    for name, text in STUBS.items():
        (d / name).write_text(text)
    out = d / "judge.so"
    subprocess.run(["cc", "-shared", "-fPIC", "-O1", "-o", str(out), str(d / "harness.c"), f"-I{d}", f"-I{SRC}"],
                   check=True)
    lib = ctypes.CDLL(str(out))
    lib.h_schedule.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint32]
    lib.h_tick.argtypes = [ctypes.c_uint32]
    lib.h_strike.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint8, ctypes.c_uint8]
    lib.h_landing.argtypes = [ctypes.c_int16]
    lib.h_probs.argtypes = [ctypes.c_void_p]
    return lib


class Ev(ctypes.Structure):
    _pack_ = 1
    _fields_ = [("seq", ctypes.c_uint16), ("t", ctypes.c_uint32), ("cls", ctypes.c_uint8), ("conf", ctypes.c_uint8),
                ("expected", ctypes.c_uint8), ("err", ctypes.c_int16), ("verdict", ctypes.c_uint8)]


def events(lib):
    n = ctypes.c_int.in_dll(lib, "n_ev").value
    arr = (Ev * 512).in_dll(lib, "ev")
    return [(arr[i].verdict, arr[i].expected, arr[i].t, arr[i].err) for i in range(n)]


def run(lib, beats_s, strikes, bpm=60.0, t0=1_000_000, tick_ms=10):
    """beats_s: scheduled times (s, from t0) of class FORWARD; strikes: [(t_strike_s, t_arrive_s)]."""
    n = len(beats_s)
    beat_x100 = np.array([round((b * bpm / 60 + 1) * 100) for b in beats_s], dtype=np.uint16)
    cls = np.full(n, int(StepClass.FORWARD), dtype=np.uint8)
    lib.h_schedule(n, beat_x100.ctypes.data, cls.ctypes.data, int(bpm * 10), t0)
    ctypes.c_int.in_dll(lib, "n_ev").value = 0
    pending = sorted(strikes, key=lambda s: s[1])
    end = max([b for b in beats_s] + [s[1] for s in strikes]) + 2.0
    t = 0.0
    while t < end:
        while pending and pending[0][1] <= t:
            ts, _ = pending.pop(0)
            lib.h_strike(t0 + int(t * 1e6), t0 + int(ts * 1e6), int(StepClass.FORWARD), 200)
        lib.h_tick(t0 + int(t * 1e6))
        t += tick_ms / 1000
    return events(lib)


def test_late_strike_is_not_missed():
    lib = build()
    lat = lib.h_latency_ms() / 1000
    win2 = 0.300                                  # 2 × the default 150 ms window
    # Strike at the very edge of the match window, delivered with the full detection latency.
    for late in (0.0, 0.15, 0.29):
        ev = run(lib, [1.0], [(1.0 + late, 1.0 + late + lat - 0.06)])
        v = [e[0] for e in ev]
        assert MISSED not in v, (late, ev)
        assert v.count(CORRECT) + v.count(OFF_BEAT) == 1, (late, ev)
    # No strike at all: missed once, after 2 windows + the latency.
    ev = run(lib, [1.0], [])
    assert [e[0] for e in ev] == [MISSED]
    # ... and not before: a strike arriving just inside 2 windows + latency still counts.
    ev = run(lib, [1.0], [(1.0 + win2 - 0.005, 1.0 + win2 + lat - 0.015)])
    assert [e[0] for e in ev] == [OFF_BEAT], ev


def test_missed_step_is_not_matched_again():
    lib = build()
    lat = lib.h_latency_ms() / 1000
    # A strike arriving after the step was already given up (2 windows + the latency +
    # judge.c LANDING_BACK_MS, 289 ms) is an extra, not a second verdict.
    ev = run(lib, [1.0], [(1.2, 1.0 + 0.3 + lat + 0.289 + 0.2)])
    assert [e[0] for e in ev] == [MISSED, EXTRA], ev


def test_step_is_timed_from_the_landing_not_the_detector_anchor():
    """The detector anchors the window on the landing's last after-shock; the
    classifier's landing (first contact) is earlier, and the step's time."""
    lib = build()
    lat = lib.h_latency_ms() / 1000
    anchor = 1.170                                  # detector: 170 ms after the beat (off beat if used)
    lib.h_landing(lib_win_pre() - 16)               # first contact 16 samples (154 ms) earlier: +16 ms
    ev = run(lib, [1.0], [(anchor, anchor + lat)])
    assert [e[0] for e in ev] == [CORRECT], ev
    assert abs(ev[0][3] - 16) <= 1, ev               # timing error from the landing
    # The event's time is the landing, so time - timing error is the step's own time:
    # the app places each verdict on its step that way, within 40 ms (session_score.dart).
    land = 1_000_000 + int(anchor * 1e6) - 16 * 1_000_000 // 104
    assert abs(ev[0][2] - land) <= 1, ev
    assert abs(ev[0][2] - ev[0][3] * 1000 - (1_000_000 + 1_000_000)) <= 1000, ev   # beat 2 at 60 bpm = t0 + 1 s
    lib.h_landing(lib_win_pre())                    # landing = anchor: the old behaviour
    ev = run(lib, [1.0], [(anchor, anchor + lat)])
    assert [e[0] for e in ev] == [OFF_BEAT], ev


def test_every_judged_event_points_back_at_its_step():
    """For any landing offset, an event's time minus its timing error is its
    step's time (within the 1 ms rounding): what the app places verdicts by."""
    lib = build()
    lat = lib.h_latency_ms() / 1000
    for off in (-30, -20, -10, 0, 3):
        lib.h_landing(lib_win_pre() + off)
        for late in (-0.1, 0.0, 0.12, 0.25):
            anchor = 1.0 + late - off / 104       # so that the landing is `late` after the beat
            ev = [e for e in run(lib, [1.0], [(anchor, anchor + lat)]) if e[0] in (CORRECT, OFF_BEAT)]
            assert len(ev) == 1, (off, late, ev)
            assert abs(ev[0][2] - ev[0][3] * 1000 - 2_000_000) <= 1000, (off, late, ev)


def lib_win_pre() -> int:
    return 100                                      # stepdet.h WIN_PRE_SAMPLES


def test_touch_is_never_reported_missed_but_is_judged_when_struck():
    lib = build()
    lat = lib.h_latency_ms() / 1000
    touch = 0x80                                    # DT_SCHED_TOUCH
    beat_x100 = np.array([200, 300], dtype=np.uint16)          # beats 2, 3: t0 + 1 s, t0 + 2 s at 60 bpm
    side_in = int(StepClass.SIDE_IN)
    for struck in (False, True):
        cls = np.array([int(StepClass.SIDE_OUT), side_in | touch], dtype=np.uint8)
        lib.h_schedule(2, beat_x100.ctypes.data, cls.ctypes.data, 600, 1_000_000)
        ctypes.c_int.in_dll(lib, "n_ev").value = 0
        if struck:                                  # the touch is detected, on time, called side_in
            lib.h_strike(1_000_000 + int((2.0 + lat) * 1e6), 1_000_000 + 2_000_000, side_in, 200)
        for k in range(600):
            lib.h_tick(1_000_000 + k * 10_000)
        v = [(e[0], e[1]) for e in events(lib)]
        side_out = int(StepClass.SIDE_OUT)
        if struck:
            assert sorted(v) == sorted([(CORRECT, side_in), (MISSED, side_out)]), v   # class without the flag
        else:
            assert v == [(MISSED, side_out)], v      # only the step with weight is missed


def judge_with_probs(lib, probs: dict, expected: int, late_s: float = 0.0):
    """One step of class `expected` at 1 s (60 bpm), struck `late_s` after it, judged
    with these class probabilities. Returns (verdict, reported class, confidence)."""
    p = np.zeros(13, dtype=np.float32)
    for c, v in probs.items():
        p[int(c)] = v
    lib.h_probs(p.ctypes.data)
    lat = lib.h_latency_ms() / 1000
    beat_x100 = np.array([200], dtype=np.uint16)
    cls = np.array([int(expected)], dtype=np.uint8)
    lib.h_schedule(1, beat_x100.ctypes.data, cls.ctypes.data, 600, 1_000_000)
    ctypes.c_int.in_dll(lib, "n_ev").value = 0
    t = 1.0 + late_s
    lib.h_strike(1_000_000 + int((t + lat) * 1e6), 1_000_000 + int(t * 1e6), 0, 0)
    arr = (Ev * 512).in_dll(lib, "ev")
    out = (arr[0].verdict, arr[0].cls, arr[0].conf)
    lib.h_probs(None)
    return out


def test_with_probabilities_a_step_is_judged_by_the_expected_steps_probability():
    lib = build()
    S = StepClass
    assert lib.h_p_threshold() == 26                              # 0.10 x 255
    # A side step out where the routine has a step in: wrong, and reported as what was danced.
    v, cls, conf = judge_with_probs(lib, {S.SIDE_OUT: 0.95, S.SIDE_IN: 0.02, S.BACK_OUT: 0.03}, S.SIDE_IN)
    assert (v, cls, conf) == (WRONG, int(S.SIDE_OUT), 5)          # confidence = P(expected) x 255
    # Not the top call, but likely enough (a sloppy diagonal): correct.
    v, cls, conf = judge_with_probs(lib, {S.FORWARD_OUT: 0.6, S.FORWARD: 0.3, S.SIDE_OUT: 0.1}, S.FORWARD)
    assert (v, cls, conf) == (CORRECT, int(S.FORWARD_OUT), 77)
    # The threshold: 0.10 passes, 0.09 is wrong.
    assert judge_with_probs(lib, {S.BACK: 0.9, S.FORWARD: 0.10}, S.FORWARD)[0] == CORRECT
    assert judge_with_probs(lib, {S.BACK: 0.91, S.FORWARD: 0.09}, S.FORWARD)[0] == WRONG
    # Likely enough but late: off beat, as before.
    assert judge_with_probs(lib, {S.FORWARD: 0.8, S.FORWARD_OUT: 0.2}, S.FORWARD, late_s=0.2)[0] == OFF_BEAT


def test_without_probabilities_only_a_confident_different_call_is_wrong():
    """The rule classifier has no probabilities: the call's own confidence (160)."""
    lib = build()
    lat = lib.h_latency_ms() / 1000
    for conf, verdict in ((159, CORRECT), (160, WRONG)):
        beat_x100 = np.array([200], dtype=np.uint16)
        cls = np.array([int(StepClass.SIDE_IN)], dtype=np.uint8)
        lib.h_schedule(1, beat_x100.ctypes.data, cls.ctypes.data, 600, 1_000_000)
        ctypes.c_int.in_dll(lib, "n_ev").value = 0
        lib.h_strike(1_000_000 + int((1.0 + lat) * 1e6), 2_000_000, int(StepClass.BACK_OUT), conf)
        assert events(lib)[0][0] == verdict, (conf, events(lib))


def test_classifier_gets_the_routine_classes():
    """Dance mode passes the schedule's classes to the classifier as a bit mask."""
    lib = build()
    classes = [StepClass.FORWARD_OUT, StepClass.BACK_IN, StepClass.FORWARD_OUT, StepClass.IN_PLACE]
    beat_x100 = np.array([100, 200, 300, 400], dtype=np.uint16)
    cls = np.array([int(c) for c in classes], dtype=np.uint8)
    lib.h_schedule(len(cls), beat_x100.ctypes.data, cls.ctypes.data, 600, 1_000_000)
    lib.h_strike(1_100_000, 1_000_000, int(StepClass.FORWARD_OUT), 200)
    want = sum(1 << int(c) for c in set(classes))
    assert ctypes.c_uint16.in_dll(lib, "last_vocab").value == want


def test_simulated_strikes_get_one_verdict_each():
    """Beats = the true landings of simulated routines (both simulators); strikes = the
    detector's anchors, delivered when the detector emits them. Every scheduled step
    gets exactly one verdict, and a step with a matching strike is never MISSED."""
    lib = build()
    emit_lag = node.NEW_DETECTOR.win_post / 104 + 0.01
    for k in range(3):
        sts = realsim.gen_routine((300 + k, realsim.AUD_REAL, {}, "judge"))
        for st in sts:
            fu = st["fused"]
            beats = [e["t_c"] - 1.0 for e in st["events"]]          # schedule starts at t0 (= stream 1.0 s)
            anchors = node.detect_swing(fu, node.NEW_DETECTOR)
            strikes = [(fu["t"][a] - 1.0, fu["t"][a] - 1.0 + emit_lag) for a in anchors if fu["t"][a] > 1.0]
            ev = run(lib, beats, strikes)
            per_step = {}
            for v, exp, t, err in ev:
                if v != EXTRA:
                    key = t - err * 1000 if v != MISSED else t
                    per_step.setdefault(round(key / 1e4), []).append(v)
            assert all(len(v) == 1 for v in per_step.values()), per_step
            assert len(per_step) == len(beats), (len(per_step), len(beats))


if __name__ == "__main__":
    test_late_strike_is_not_missed()
    test_missed_step_is_not_matched_again()
    test_simulated_strikes_get_one_verdict_each()
    print("judge ok")
