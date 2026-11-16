// Wavefolder: a Phase effect plugin. Drives the signal into a sine wavefolder (the West Coast
// synth sound: more drive folds the wave back on itself, adding bright harmonics), with an
// offset for even harmonics, a one-pole tone filter after the fold, and a dry/wet mix.
//
// Build: make -C sdk   (see sdk/README.md)

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>

enum { P_DRIVE, P_SYMMETRY, P_TONE, P_MIX, P_OUTPUT, P_COUNT };

static const PhaseParam params[P_COUNT] = {
    [P_DRIVE]    = { "drive", "Drive", "dB", 0, 36, 12, 0, 0, NULL, "Gain into the folder: more folds, more harmonics" },
    [P_SYMMETRY] = { "symmetry", "Symmetry", "", -1, 1, 0, 0, 0, NULL, "Offset before folding: off-centre adds even harmonics" },
    [P_TONE]     = { "tone", "Tone", "Hz", 200, 20000, 8000, 0, PHASE_PARAM_LOG, NULL, "Low-pass after the folder" },
    [P_MIX]      = { "mix", "Mix", "", 0, 1, 1, 0, 0, NULL, "Dry/wet" },
    [P_OUTPUT]   = { "output", "Output", "dB", -24, 12, -6, 0, 0, NULL, "Level after the folder" },
};

typedef struct {
    double sr;
    float v[P_COUNT];
    // Smoothed values, so knob moves don't click.
    float drive, offset, mix, out;
    float coef;          // tone filter coefficient
    float lpL, lpR;      // tone filter state
    float dcL, dcR, dcxL, dcxR; // DC blocker state
} Folder;

static float db(float x) { return powf(10.0f, x / 20.0f); }

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Folder *f = self;
    if (index >= P_COUNT) return;
    f->v[index] = value;
    if (index == P_TONE) f->coef = 1.0f - expf(-2.0f * (float)M_PI * value / (float)f->sr);
}

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Folder *f = calloc(1, sizeof(Folder));
    if (!f) return NULL;
    f->sr = sample_rate;
    for (uint32_t i = 0; i < P_COUNT; i++) set_param(f, i, params[i].def);
    f->drive = db(f->v[P_DRIVE]);
    f->offset = f->v[P_SYMMETRY];
    f->mix = f->v[P_MIX];
    f->out = db(f->v[P_OUTPUT]);
    return f;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) {
    Folder *f = self;
    f->lpL = f->lpR = f->dcL = f->dcR = f->dcxL = f->dcxR = 0;
}

// The fold: sin() of the driven signal wraps any level back into [-1, 1].
static inline float fold(float x) { return sinf(x * (float)M_PI_2); }

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Folder *f = self;
    const float k = 0.002f; // per-sample smoothing
    const float tDrive = db(f->v[P_DRIVE]), tOff = f->v[P_SYMMETRY], tMix = f->v[P_MIX], tOut = db(f->v[P_OUTPUT]);
    const float r = 0.995f; // DC blocker pole
    for (uint32_t i = 0; i < frames; i++) {
        f->drive += (tDrive - f->drive) * k;
        f->offset += (tOff - f->offset) * k;
        f->mix += (tMix - f->mix) * k;
        f->out += (tOut - f->out) * k;

        float l = fold(left[i] * f->drive + f->offset * 0.5f);
        float rr = fold(right[i] * f->drive + f->offset * 0.5f);
        // The offset leaves DC behind: block it.
        float yl = l - f->dcxL + r * f->dcL; f->dcxL = l; f->dcL = yl;
        float yr = rr - f->dcxR + r * f->dcR; f->dcxR = rr; f->dcR = yr;
        f->lpL += (yl - f->lpL) * f->coef;
        f->lpR += (yr - f->lpR) * f->coef;
        left[i] = (left[i] * (1 - f->mix) + f->lpL * f->mix) * f->out;
        right[i] = (right[i] * (1 - f->mix) + f->lpR * f->mix) * f->out;
    }
    // Keep denormals out of the filter state.
    if (fabsf(f->lpL) < 1e-20f) f->lpL = 0;
    if (fabsf(f->lpR) < 1e-20f) f->lpR = 0;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.wavefolder",
    .name = "Wavefolder",
    .vendor = "Phase Examples",
    .version = "1.0.0",
    .description = "Sine wavefolder with symmetry, tone and mix",
    .kind = PHASE_PLUGIN_EFFECT,
    .param_count = P_COUNT,
    .params = params,
    .create = create,
    .destroy = destroy,
    .reset = reset,
    .set_param = set_param,
    .process = process,
};

PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t index) {
    return index == 0 ? &descriptor : NULL;
}
