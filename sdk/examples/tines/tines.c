// Tines: a Phase instrument plugin. A 16-voice, two-operator FM synth: a sine modulator bends
// the phase of a sine carrier, and the modulation fades faster than the note, so each note
// starts bright and mellows (an electric piano tine, a bell, or a reed, by the ratio).
//
// Build: make -C sdk   (see sdk/README.md)

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VOICES 16

enum { P_CHARACTER, P_INDEX, P_BRIGHT_DECAY, P_ATTACK, P_DECAY, P_SUSTAIN, P_RELEASE, P_SPREAD, P_LEVEL, P_COUNT };

static const char *const characters[] = { "Tine", "Bell", "Reed" };
// Modulator:carrier frequency ratio per character.
static const float ratios[] = { 1.0f, 3.5f, 2.0f };

static const PhaseParam params[P_COUNT] = {
    [P_CHARACTER]    = { "character", "Character", "", 0, 2, 0, 1, 0, characters, "Modulator ratio: tine 1:1, bell 3.5:1, reed 2:1" },
    [P_INDEX]        = { "index", "FM", "", 0, 10, 3, 0, 0, NULL, "Modulation index at the start of a note: brightness" },
    [P_BRIGHT_DECAY] = { "brightDecay", "FM decay", "s", 0.02f, 5, 0.6f, 0, PHASE_PARAM_LOG, NULL, "How fast the brightness fades" },
    [P_ATTACK]       = { "attack", "Attack", "s", 0.001f, 2, 0.002f, 0, PHASE_PARAM_LOG, NULL, NULL },
    [P_DECAY]        = { "decay", "Decay", "s", 0.02f, 8, 1.5f, 0, PHASE_PARAM_LOG, NULL, NULL },
    [P_SUSTAIN]      = { "sustain", "Sustain", "", 0, 1, 0.3f, 0, 0, NULL, NULL },
    [P_RELEASE]      = { "release", "Release", "s", 0.005f, 5, 0.4f, 0, PHASE_PARAM_LOG, NULL, NULL },
    [P_SPREAD]       = { "spread", "Spread", "", 0, 1, 0.3f, 0, 0, NULL, "Stereo spread across the keyboard" },
    [P_LEVEL]        = { "level", "Level", "dB", -36, 6, -8, 0, 0, NULL, NULL },
};

typedef enum { IDLE, ATTACK, DECAY, SUSTAIN, RELEASE } Stage;

typedef struct {
    int pitch;
    float velocity;
    double phaseC, phaseM, incC, incM;
    float env, mod;       // amplitude envelope, modulation envelope
    Stage stage;
    float panL, panR;
    uint32_t age;         // for stealing the oldest voice
} Voice;

typedef struct {
    double sr;
    float v[P_COUNT];
    Voice voices[VOICES];
    uint32_t clock;
} Tines;

static float db(float x) { return powf(10.0f, x / 20.0f); }
// Per-sample multiplier that falls to 1/1000 in `seconds`.
static float fall(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Tines *t = calloc(1, sizeof(Tines));
    if (!t) return NULL;
    t->sr = sample_rate;
    for (int i = 0; i < P_COUNT; i++) t->v[i] = params[i].def;
    return t;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) {
    Tines *t = self;
    memset(t->voices, 0, sizeof(t->voices));
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Tines *t = self;
    if (index < P_COUNT) t->v[index] = value;
}

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Tines *t = self;
    Voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (t->voices[i].stage == IDLE) v = &t->voices[i];
    if (!v) { // steal the oldest
        v = &t->voices[0];
        for (int i = 1; i < VOICES; i++) if (t->voices[i].age < v->age) v = &t->voices[i];
    }
    double freq = 440.0 * pow(2.0, (pitch - 69) / 12.0);
    int c = (int)(t->v[P_CHARACTER] + 0.5f);
    if (c < 0) c = 0; if (c > 2) c = 2;
    v->pitch = pitch;
    v->velocity = velocity;
    v->incC = freq / t->sr;
    v->incM = freq * ratios[c] / t->sr;
    v->phaseC = v->phaseM = 0;
    v->mod = 1;
    v->stage = ATTACK;
    v->age = ++t->clock;
    float pan = 0.5f + (float)(pitch - 60) / 48.0f * t->v[P_SPREAD];
    if (pan < 0) pan = 0; if (pan > 1) pan = 1;
    v->panL = cosf(pan * (float)M_PI_2);
    v->panR = sinf(pan * (float)M_PI_2);
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Tines *t = self;
    for (int i = 0; i < VOICES; i++) {
        Voice *v = &t->voices[i];
        if (v->stage != IDLE && v->stage != RELEASE && v->pitch == pitch) v->stage = RELEASE;
    }
}

static void all_notes_off(PhaseInstance *self) {
    Tines *t = self;
    for (int i = 0; i < VOICES; i++) if (t->voices[i].stage != IDLE) t->voices[i].stage = RELEASE;
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Tines *t = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const float attackStep = 1.0f / (float)(t->v[P_ATTACK] * t->sr);
    const float decayMul = fall(t->sr, t->v[P_DECAY]), releaseMul = fall(t->sr, t->v[P_RELEASE]);
    const float modMul = fall(t->sr, t->v[P_BRIGHT_DECAY]);
    const float sustain = t->v[P_SUSTAIN], index = t->v[P_INDEX], gain = db(t->v[P_LEVEL]);
    const double twoPi = 2.0 * M_PI;
    for (int i = 0; i < VOICES; i++) {
        Voice *v = &t->voices[i];
        if (v->stage == IDLE) continue;
        for (uint32_t n = 0; n < frames; n++) {
            switch (v->stage) {
            case ATTACK: v->env += attackStep; if (v->env >= 1) { v->env = 1; v->stage = DECAY; } break;
            case DECAY: v->env = sustain + (v->env - sustain) * decayMul; if (v->env - sustain < 1e-4f) v->stage = SUSTAIN; break;
            case SUSTAIN: v->env = sustain; break;
            case RELEASE: v->env *= releaseMul; break;
            case IDLE: break;
            }
            v->mod *= modMul;
            float m = sinf((float)(twoPi * v->phaseM)) * index * (0.15f + 0.85f * v->mod) * (0.4f + 0.6f * v->velocity);
            float s = sinf((float)(twoPi * v->phaseC) + m) * v->env * v->velocity * gain;
            left[n] += s * v->panL;
            right[n] += s * v->panR;
            v->phaseC += v->incC; if (v->phaseC >= 1) v->phaseC -= 1;
            v->phaseM += v->incM; if (v->phaseM >= 1) v->phaseM -= 1;
        }
        if (v->stage == RELEASE && v->env < 1e-4f) { v->stage = IDLE; v->env = 0; }
        if (v->stage == SUSTAIN && sustain < 1e-4f) { v->stage = IDLE; v->env = 0; }
    }
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.tines",
    .name = "Tines",
    .vendor = "Phase Examples",
    .version = "1.0.0",
    .description = "16-voice two-operator FM: electric piano tines, bells and reeds",
    .kind = PHASE_PLUGIN_INSTRUMENT,
    .param_count = P_COUNT,
    .params = params,
    .create = create,
    .destroy = destroy,
    .reset = reset,
    .set_param = set_param,
    .process = process,
    .note_on = note_on,
    .note_off = note_off,
    .all_notes_off = all_notes_off,
};

PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t index) {
    return index == 0 ? &descriptor : NULL;
}
