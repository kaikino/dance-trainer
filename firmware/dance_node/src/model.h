#pragma once
#include <stdint.h>
#include <stdbool.h>
#include "stepdet.h"

#ifdef __cplusplus
extern "C" {
#endif

// Single entry point used by the judge: the rule classifier (-DDT_CLASSIFIER_RULES,
// the default build), the XGBoost trees (-DDT_CLASSIFIER_XGB, xgb.c) or the CNN
// from ml/train.py (cnn.c).
// vocab: the routine's classes as a bit mask (0 = any); see rules_classify().
// landing (may be NULL): the window index of the landing, first contact as
// rules.c finds it (rules_features_t.imp). The window's own strike index
// (WIN_PRE_SAMPLES) is the detector's anchor, the landing's last after-shock,
// typically ~150 ms later; the judge times the step from the landing.
// probs (may be NULL; DT_CLASS_COUNT entries): every class's probability, from
// the classifier's own output (XGBoost, CNN: not limited to the routine), so the
// judge can ask how likely the expected step was; probs[0] = -1 when the
// classifier has none (the rule classifier).
dt_step_class_t classify(const step_window_t *w, uint16_t vocab, uint8_t *confidence, int16_t *landing,
                         float *probs);
const char *classifier_name(void);

// Per-strike rule features over serial (`rulesdbg on|off`, or build with
// RULESDBG=1). See docs/bench-check.md.
void rules_debug_set(bool on);
bool rules_debug(void);

// Runs the CNN on the embedded test windows and prints idx,class,conf,us over
// serial. Compare with `ml/export.py --selftest`.
void model_selftest(void);

#ifdef __cplusplus
}
#endif
