#include "judge.h"
#include "model.h"
#include "stepdet.h"
#include <stdlib.h>
#include <string.h>
#include "dt_port.h"
#include "FreeRTOS.h"
#include "task.h"
#include "queue.h"

static const char *TAG = "judge";

// How far before the window's anchor (the strike index) the classifier's landing
// can be: rules.c searches RULE_IMPACT_BACK = 30 samples back (289 ms at 104 Hz).
// A step's event arrives DETECT_LATENCY_MS after the anchor, so up to this much
// later after the landing it is judged by.
#define LANDING_BACK_MS ((30 * 1000 + 103) / 104)

// Judging a step's class. With class probabilities (XGBoost, CNN): wrong when
// the expected step's probability is under P_THRESHOLD / 255 (0.10). Chosen on
// the recordings, each dancer scored by a model that never saw them: 97.9% of
// correctly danced steps pass, 97.8% of wrong steps are caught; the old rule
// below caught 60.9%. Without probabilities (the rule classifier): wrong only
// when the call differs and its confidence is at least THRESHOLD (160).
#define P_THRESHOLD_DEFAULT 26
#define THRESHOLD_DEFAULT   160

// Judging a step's timing: on the beat when it lands within this many ms of it,
// either side (300 ms in all). A landing is matched to a step up to twice this
// away. The app sets it each session (DT_CMD_SET_WINDOW; protocol.dart
// judgeWindowMs), so the two must agree.
#define WINDOW_MS_DEFAULT   150
extern QueueHandle_t window_q, haptic_q, event_q;

typedef struct {
    uint32_t t_us;        // absolute node time of this beat
    uint8_t  cls;
    bool     touch;       // no weight: judged if struck, never reported missed (DT_SCHED_TOUCH)
    bool     matched;
    bool     reported_missed;
} sched_step_t;

static struct {
    dt_mode_t mode;
    uint32_t t0_us;
    uint16_t bpm_x10;
    uint16_t n;
    sched_step_t steps[DT_SCHED_MAX_STEPS];
    uint16_t pending_n;                  // steps received so far during a push
    dt_sched_step_t pending[DT_SCHED_MAX_STEPS];
    uint8_t  threshold;                  // rule classifier: the call's confidence
    uint8_t  p_threshold;                // with probabilities: P(expected step) x 255
    uint16_t window_ms;
    uint16_t seq;
    uint16_t vocab;                      // classes in the schedule (bit c = class c), for the classifier
} J;

void judge_init(void)
{
    memset(&J, 0, sizeof J);
    J.threshold = THRESHOLD_DEFAULT;
    J.p_threshold = P_THRESHOLD_DEFAULT;
    J.window_ms = WINDOW_MS_DEFAULT;
}

void judge_schedule_begin(const dt_sched_header_t *h)
{
    J.bpm_x10 = h->bpm_x10;
    J.pending_n = 0;
    DT_LOGI(TAG, "schedule preset=%u bpm=%.1f steps=%u", h->preset_id, h->bpm_x10 / 10.0f, h->n_steps);
}

void judge_schedule_add(const dt_sched_step_t *s, int n)
{
    for (int i = 0; i < n && J.pending_n < DT_SCHED_MAX_STEPS; i++) J.pending[J.pending_n++] = s[i];
}

void judge_start(dt_mode_t mode, uint32_t t0_node_us)
{
    J.mode = mode;
    J.t0_us = t0_node_us;
    J.seq = 0;
    J.n = J.pending_n;
    J.vocab = 0;
    float beat_us = 60e6f / (J.bpm_x10 / 10.0f);
    for (int i = 0; i < J.n; i++) {
        J.steps[i].t_us = t0_node_us + (uint32_t)((J.pending[i].beat_x100 / 100.0f - 1.0f) * beat_us);
        J.steps[i].cls = J.pending[i].step_class & DT_SCHED_CLASS_MASK;
        J.steps[i].touch = (J.pending[i].step_class & DT_SCHED_TOUCH) != 0;
        if (J.steps[i].cls < DT_CLASS_COUNT) J.vocab |= (uint16_t)(1u << J.steps[i].cls);
        J.steps[i].matched = false;
        J.steps[i].reported_missed = false;
    }
    DT_LOGI(TAG, "start mode=%d t0=%lu n=%u", mode, (unsigned long)t0_node_us, J.n);
}

void judge_stop(void) { J.mode = DT_MODE_IDLE; }
// The threshold the build judges with: the rule classifier's call confidence,
// or P(expected step) x 255 for a classifier with probabilities.
void judge_set_threshold(uint8_t c)
{
#ifdef DT_CLASSIFIER_RULES
    J.threshold = c;
#else
    J.p_threshold = c;
#endif
}
void judge_set_window(uint16_t ms) { J.window_ms = ms; }
dt_mode_t judge_mode(void) { return J.mode; }

static void emit(dt_step_event_t *e, uint8_t haptic)
{
    e->seq = J.seq++;
    if (xQueueSend(event_q, e, 0) != pdTRUE) DT_LOGW(TAG, "event_q full");
    if (haptic) xQueueSend(haptic_q, &haptic, 0);
}

// Nearest open scheduled step (not matched, not already reported missed) within
// ±2 windows of t. Returns index or -1.
static int nearest(uint32_t t)
{
    int best = -1; int32_t best_d = 0;
    for (int i = 0; i < J.n; i++) {
        if (J.steps[i].matched || J.steps[i].reported_missed) continue;
        int32_t d = (int32_t)(t - J.steps[i].t_us) / 1000;
        if (abs(d) <= J.window_ms * 2 && (best < 0 || abs(d) < abs(best_d))) { best = i; best_d = d; }
    }
    return best;
}

static void judge_step(const step_window_t *w)
{
    uint8_t conf;
    int16_t landing = WIN_PRE_SAMPLES;
    float p[DT_CLASS_COUNT];
    p[0] = -1.0f;
    // Dance mode: the classifier knows which steps this routine uses, so a call
    // between two sectors goes to the routine's step (docs/preset-format.md).
    dt_step_class_t cls = classify(w, J.mode == DT_MODE_DANCE ? J.vocab : 0, &conf, &landing, p);
    const bool have_p = p[0] >= 0.0f;
    if (have_p && J.mode == DT_MODE_DANCE) {
        // Report what the model saw, not limited to the routine: the step is judged
        // by the expected step's probability below, and a wrong step should say
        // what was danced instead (a side step, not the routine step next to it).
        int best = 0;
        for (int k = 1; k < DT_CLASS_COUNT; k++) if (p[k] > p[best]) best = k;
        cls = (dt_step_class_t)best;
        conf = (uint8_t)(p[best] * 255.0f + 0.5f);
    }
    // The step's time is its first contact, which the classifier found, not the
    // window's strike index: the detector anchors that on the landing's last
    // after-shock (toe, heel, weight transfer), ~150 ms after the foot is down.
    uint32_t t_land = w->t_strike_us + (uint32_t)((int32_t)(landing - WIN_PRE_SAMPLES) * 1000000 / 104);
    dt_step_event_t e = {
        .t_strike_node_us = w->t_strike_us,
        .step_class = cls, .confidence = conf,
        .expected_class = DT_CLASS_NONE, .timing_err_ms = 0,
        .verdict = DT_VERDICT_UNJUDGED,
    };

    // Capture (recording for training): the event keeps the detector's anchor,
    // which the recordings cut their windows around, as the training data was.
    if (J.mode != DT_MODE_DANCE) { emit(&e, 0); return; }

    // Dance: the event's time is the landing, the time the step is judged by, so
    // time - timing_err_ms is exactly the scheduled step's time; the app places
    // the verdict on its step that way, within 40 ms (session_score.dart).
    e.t_strike_node_us = t_land;
    int i = nearest(t_land);
    if (i < 0) { e.verdict = DT_VERDICT_EXTRA; emit(&e, DT_HAPTIC_DOUBLE); return; }

    sched_step_t *s = &J.steps[i];
    s->matched = true;
    e.expected_class = s->cls;
    e.timing_err_ms = (int16_t)((int32_t)(t_land - s->t_us) / 1000);

    bool wrong;
    if (have_p) {
        // How likely the expected step was; the event carries it as its confidence.
        e.confidence = s->cls < DT_CLASS_COUNT ? (uint8_t)(p[s->cls] * 255.0f + 0.5f) : 0;
        wrong = e.confidence < J.p_threshold;
    } else {
        wrong = cls != s->cls && conf >= J.threshold;   // only a confident different call
    }
    if (wrong) {
        e.verdict = DT_VERDICT_WRONG_STEP; emit(&e, DT_HAPTIC_DOUBLE);
    } else if (abs(e.timing_err_ms) > J.window_ms) {
        e.verdict = DT_VERDICT_OFF_BEAT; emit(&e, DT_HAPTIC_SHORT);
    } else {
        e.verdict = DT_VERDICT_CORRECT; emit(&e, 0);
    }
}

// Steps whose window closed with no strike are reported as missed. A strike can be
// matched up to 2 windows after its beat (by its landing) and reaches this task
// DETECT_LATENCY_MS after the detector's anchor (which waits for WIN_POST_SAMPLES),
// which is up to LANDING_BACK_MS after the landing, so a step is only given up
// after all three.
static void check_missed(void)
{
    if (J.mode != DT_MODE_DANCE) return;
    uint32_t now = dt_now_us();
    for (int i = 0; i < J.n; i++) {
        sched_step_t *s = &J.steps[i];
        if (s->matched || s->reported_missed) continue;
        if ((int32_t)(now - s->t_us) / 1000 > J.window_ms * 2 + DETECT_LATENCY_MS + LANDING_BACK_MS) {
            s->reported_missed = true;
            if (s->touch) continue;   // an undetected touch is not a mistake: no event, no buzz
            dt_step_event_t e = {
                .t_strike_node_us = s->t_us, .step_class = DT_CLASS_NONE, .confidence = 0,
                .expected_class = s->cls, .timing_err_ms = 0, .verdict = DT_VERDICT_MISSED,
            };
            emit(&e, DT_HAPTIC_SHORT);
        }
    }
}

void infer_judge_task(void *arg)
{
    step_window_t w;
    for (;;) {
        if (xQueueReceive(window_q, &w, pdMS_TO_TICKS(50)) == pdTRUE) judge_step(&w);
        check_missed();
    }
}
