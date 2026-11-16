// Template: start a Phase plugin from this file. It is a working effect (a tremolo locked to
// the song's beat) that uses every part of the interface an effect can: parameters, including
// a choice; per-instance state; reset; and the transport, to stay in time with the song.
//
// To make your own:
//   1. Copy this folder to sdk/examples/<yours>/ (or anywhere, with its own Makefile line).
//   2. Change the id (reverse-DNS, unique), name, vendor, and the parameters.
//   3. Write process(). Keep it real-time safe: no malloc, locks, I/O or logging in it.
//   4. make -C sdk, then make -C sdk install (or set PHASE_PLUGIN_PATH), and
//      Effects › Add Effect › Phase Plugins › Reload Plugins in Phase.
//
// An instrument is the same, with kind PHASE_PLUGIN_INSTRUMENT, note_on/note_off/all_notes_off,
// and a process() that writes (not adds) its output: see ../tines/tines.c.

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>

enum { P_RATE, P_DEPTH, P_SHAPE, P_COUNT };

static const char *const shapes[] = { "Sine", "Square", "Ramp" };
// Note values for the rate choice, in beats.
static const char *const rates[] = { "1/1", "1/2", "1/4", "1/8", "1/16" };
static const double beatsPerCycle[] = { 4, 2, 1, 0.5, 0.25 };

static const PhaseParam params[P_COUNT] = {
    [P_RATE]  = { "rate", "Rate", "", 0, 4, 3, 1, 0, rates, "One cycle per note value, locked to the song's beat" },
    [P_DEPTH] = { "depth", "Depth", "", 0, 1, 0.6f, 0, 0, NULL, "How far the level dips" },
    [P_SHAPE] = { "shape", "Shape", "", 0, 2, 0, 1, 0, shapes, NULL },
};

typedef struct {
    double sr;
    float v[P_COUNT];
    double tempo;   // from set_transport
    double beat;    // song position at the next sample
    int playing;
    double freeBeat; // keeps the LFO moving while the transport is stopped
} Template;

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Template *t = calloc(1, sizeof(Template)); // allocate everything here, never in process()
    if (!t) return NULL;
    t->sr = sample_rate;
    t->tempo = 120;
    for (int i = 0; i < P_COUNT; i++) t->v[i] = params[i].def;
    return t;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) { ((Template *)self)->freeBeat = 0; }

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Template *t = self;
    if (index < P_COUNT) t->v[index] = value;
}

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    Template *t = self;
    t->tempo = tempo > 0 ? tempo : 120;
    t->playing = playing;
    if (playing) t->beat = beat;
}

static float lfo(double phase, int shape) {
    switch (shape) {
    case 1: return phase < 0.5 ? 1.0f : 0.0f;
    case 2: return (float)(1.0 - phase);
    default: return 0.5f + 0.5f * (float)cos(2 * M_PI * phase);
    }
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Template *t = self;
    int rate = (int)(t->v[P_RATE] + 0.5f);
    if (rate < 0) rate = 0; if (rate > 4) rate = 4;
    const int shape = (int)(t->v[P_SHAPE] + 0.5f);
    const double cycle = beatsPerCycle[rate], step = t->tempo / 60.0 / t->sr;
    double beat = t->playing ? t->beat : t->freeBeat;
    for (uint32_t i = 0; i < frames; i++) {
        double phase = fmod(beat / cycle, 1.0);
        float g = 1.0f - t->v[P_DEPTH] * (1.0f - lfo(phase, shape));
        left[i] *= g;
        right[i] *= g;
        beat += step;
    }
    if (t->playing) t->beat = beat; else t->freeBeat = beat;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.template",
    .name = "Sync Tremolo",
    .vendor = "Phase Examples",
    .version = "1.0.0",
    .description = "Tremolo locked to the song's beat (the SDK template)",
    .kind = PHASE_PLUGIN_EFFECT,
    .param_count = P_COUNT,
    .params = params,
    .create = create,
    .destroy = destroy,
    .reset = reset,
    .set_param = set_param,
    .process = process,
    .set_transport = set_transport,
};

// One library can hold several plugins: return each descriptor in turn, then NULL.
PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t index) {
    return index == 0 ? &descriptor : NULL;
}
