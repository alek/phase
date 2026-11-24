// Phyllotaxis Moiré: a Phase instrument plugin that sequences itself.
//
// Seeds sit on a sunflower spiral: seed i at angle i × the divergence angle (137.5°, the golden
// angle, packs them like a sunflower head) and radius sqrt(i). A second spiral with a slightly
// larger divergence lies over the first, turning slowly; where the two line up, moiré fringes
// form. One or more arms sweep around in time with the song, and every seed an arm passes plays
// a note, but only where the spirals coincide. Inner seeds play low notes, outer seeds high ones,
// from the notes the track holds (a chord in a clip, its velocity setting how loud) or from a scale.
//
// Everything follows from the transport position, so the picture (draw) shows exactly what plays,
// and a render is the same as playback.
//
// Build: make -C sdk SRC=../plugins PLUGINS=phyllotaxis

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define MAX_SEEDS 233
#define MAX_ARMS 6
#define VOICES 24
#define KS_LEN 8192
#define MAX_POOL 96
#define TWO_PI 6.283185307179586

enum {
    P_SEEDS, P_ANGLE, P_GROWTH,
    P_BANDS, P_TWIST, P_DRIFT, P_DENSITY,
    P_CYCLE, P_ARMS, P_QUANTIZE,
    P_MODE, P_SCALE, P_ROOT, P_LOW, P_OCTAVES, P_MAP,
    P_TIMBRE, P_DECAY, P_TONE, P_ACCENT, P_WIDTH, P_ECHO, P_LEVEL,
    P_PRESS,
    P_COUNT
};

static const char *const cycles[] = { "1 beat", "2 beats", "1 bar", "2 bars", "4 bars", "8 bars" };
static const double cycleBeats[] = { 1, 2, 4, 8, 16, 32 };
static const char *const quantizes[] = { "free", "1/8", "1/16", "1/32", "1/8T", "1/16T" };
static const double quantizeBeats[] = { 0, 0.5, 0.25, 0.125, 1.0 / 3, 1.0 / 6 };
static const char *const modes[] = { "auto", "held", "scale" };
static const char *const scaleNames[] = { "minor pent", "major pent", "minor", "dorian", "major", "lydian",
                                          "phrygian", "harm minor", "hirajoshi", "in sen", "whole tone", "chromatic" };
static const int scaleSteps[][13] = { // intervals, -1 ends
    { 0, 3, 5, 7, 10, -1 }, { 0, 2, 4, 7, 9, -1 }, { 0, 2, 3, 5, 7, 8, 10, -1 }, { 0, 2, 3, 5, 7, 9, 10, -1 },
    { 0, 2, 4, 5, 7, 9, 11, -1 }, { 0, 2, 4, 6, 7, 9, 11, -1 }, { 0, 1, 3, 5, 7, 8, 10, -1 }, { 0, 2, 3, 5, 7, 8, 11, -1 },
    { 0, 2, 3, 7, 8, -1 }, { 0, 1, 5, 7, 10, -1 }, { 0, 2, 4, 6, 8, 10, -1 }, { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, -1 },
};
static const char *const roots[] = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" };
static const char *const maps[] = { "radius", "angle", "spiral arm" };
static const char *const timbres[] = { "glass", "pluck", "mallet", "soft" };
static const char *const presses[] = { "wait", "strike" };

#define MAIN PHASE_PARAM_MAIN
static const PhaseParam params[P_COUNT] = {
    [P_SEEDS]    = { "seeds", "Seeds", "", 8, MAX_SEEDS, 89, 1, 0, NULL, "How many seeds on the spiral (Fibonacci numbers like 55, 89, 144 pack evenly)" },
    [P_ANGLE]    = { "angle", "Angle", "°", 120, 150, 137.508f, 0, MAIN, NULL, "Divergence angle between seeds: 137.5° is the golden angle; others make spokes and spiral arms" },
    [P_GROWTH]   = { "growth", "Growth", "", 0.3f, 1, 0.5f, 0, 0, NULL, "How the spiral opens out: 0.5 spaces seeds evenly, lower crowds the rim, higher the centre" },
    [P_BANDS]    = { "bands", "Moiré", "", 0, 8, 2, 0, MAIN, NULL, "Fringes between the two spirals: how many bands of playing seeds there are" },
    [P_TWIST]    = { "twist", "Twist", "", -8, 8, 3, 1, MAIN, NULL, "Winds the fringes into spiral arms (0: rings spreading from the centre)" },
    [P_DRIFT]    = { "drift", "Drift", "", -4, 4, 0.5f, 0, MAIN, NULL, "How fast the second spiral turns, in turns per 16 bars: the fringes wander and the pattern evolves" },
    [P_DENSITY]  = { "density", "Density", "", 0, 1, 0.4f, 0, MAIN, NULL, "Share of seeds that play: low leaves only the brightest fringes" },
    [P_CYCLE]    = { "cycle", "Cycle", "", 0, 5, 3, 1, MAIN, cycles, "How long an arm takes to sweep around once" },
    [P_ARMS]     = { "arms", "Arms", "", 1, MAX_ARMS, 1, 1, 0, NULL, "Sweeping arms, evenly spaced" },
    [P_QUANTIZE] = { "quantize", "Quantize", "", 0, 5, 2, 1, MAIN, quantizes, "Snap notes to a grid, or free for the spiral's own golden rhythm" },
    [P_MODE]     = { "mode", "Notes", "", 0, 2, 0, 1, 0, modes, "auto: the notes the track holds, else the scale; held: only while notes are held; scale: always the scale" },
    [P_SCALE]    = { "scale", "Scale", "", 0, 11, 0, 1, 0, scaleNames, NULL },
    [P_ROOT]     = { "root", "Root", "", 0, 11, 9, 1, 0, roots, NULL },
    [P_LOW]      = { "low", "Low note", "", 24, 84, 50, 1, 0, NULL, "Lowest note (MIDI number, 60 = middle C)" },
    [P_OCTAVES]  = { "octaves", "Octaves", "", 1, 5, 3, 1, 0, NULL, "Range from the centre of the spiral to its rim" },
    [P_MAP]      = { "map", "Pitch from", "", 0, 2, 0, 1, 0, maps, "radius: inner seeds low, outer high; angle: around the circle; spiral arm: which of 13 arms" },
    [P_TIMBRE]   = { "timbre", "Timbre", "", 0, 3, 0, 1, MAIN, timbres, NULL },
    [P_DECAY]    = { "decay", "Decay", "s", 0.05f, 6, 0.8f, 0, PHASE_PARAM_LOG | MAIN, NULL, NULL },
    [P_TONE]     = { "tone", "Tone", "", 0, 1, 0.5f, 0, 0, NULL, "Brightness" },
    [P_ACCENT]   = { "accent", "Accent", "", 0, 1, 0.6f, 0, 0, NULL, "How much louder seeds in the middle of a fringe play" },
    [P_WIDTH]    = { "width", "Width", "", 0, 1, 0.7f, 0, 0, NULL, "Pans each seed by where it sits left or right" },
    [P_ECHO]     = { "echo", "Echo", "", 0, 1, 0.3f, 0, MAIN, NULL, "Ping-pong echo, a dotted eighth" },
    [P_LEVEL]    = { "level", "Level", "dB", -36, 6, -9, 0, 0, NULL, NULL },
    [P_PRESS]    = { "press", "On key", "", 0, 1, 1, 1, MAIN, presses, "strike: a key plays the moment it's pressed, then the spiral carries on with it; wait: keys only change the notes the spiral picks from" },
};

static const char *const groups[P_COUNT] = {
    "Spiral", "Spiral", "Spiral",
    "Moiré", "Moiré", "Moiré", "Moiré",
    "Sweep", "Sweep", "Sweep",
    "Notes", "Notes", "Notes", "Notes", "Notes", "Notes",
    "Sound", "Sound", "Sound", "Sound", "Sound", "Sound", "Sound",
    "Notes",
};

// MARK: Geometry (shared by playing and drawing)

typedef struct {
    int n, arms;
    double alpha;   // divergence in turns
    float growth, bands, drift, density;
    int twist;
    double cycle, q;
} Geo;

static int iv(const float *v, int p) { return (int)lrintf(v[p]); }

static void geo(const float *v, Geo *g) {
    g->n = iv(v, P_SEEDS); if (g->n < 1) g->n = 1; if (g->n > MAX_SEEDS) g->n = MAX_SEEDS;
    g->arms = iv(v, P_ARMS); if (g->arms < 1) g->arms = 1; if (g->arms > MAX_ARMS) g->arms = MAX_ARMS;
    g->alpha = v[P_ANGLE] / 360.0;
    g->growth = v[P_GROWTH];
    g->bands = v[P_BANDS];
    g->twist = iv(v, P_TWIST);
    g->drift = v[P_DRIFT];
    g->density = v[P_DENSITY];
    int c = iv(v, P_CYCLE); if (c < 0) c = 0; if (c > 5) c = 5;
    int q = iv(v, P_QUANTIZE); if (q < 0) q = 0; if (q > 5) q = 5;
    g->cycle = cycleBeats[c];
    g->q = quantizeBeats[q];
}

static double frac(double x) { return x - floor(x); }

// Where seed i sits around the circle (turns) and how far out (0..1).
static double seedTurn(const Geo *g, int i) { return frac((i + 1) * g->alpha); }
static float seedRadius(const Geo *g, int i) { return powf((i + 0.5f) / g->n, g->growth); }
// How far seed i of the second spiral is turned from seed i of the first, in turns: `bands`
// times across the spiral from centre to rim, `twist` times around it.
static double offsetTurns(const Geo *g, int i, double beat) {
    return (double)(i + 1) * g->bands / g->n + g->twist * seedTurn(g, i) + g->drift * beat / 64.0;
}
// 1 where the spirals coincide, 0 where they're opposite.
static float coincidence(const Geo *g, int i, double beat) { return 0.5f + 0.5f * (float)cos(TWO_PI * offsetTurns(g, i, beat)); }
static float threshold(const Geo *g) { return 1.0f - g->density; }
static double armTurn(const Geo *g, int k, double beat) { return frac(beat / g->cycle + (double)k / g->arms); }

// Screen position: turn 0 is the top, turning clockwise.
static void place(double turn, float r, float *x, float *y) {
    double a = M_PI / 2 - TWO_PI * turn;
    *x = r * (float)cos(a);
    *y = r * (float)sin(a);
}

// MARK: Sound

typedef struct {
    int active, delay, timbre;
    float vel, env, envMul, attack, attackStep;
    double ph, ph2, inc, inc2;
    float mod, modMul, index, partial, partialMul;
    float panL, panR;
    float *ks; double ksDelay; int ksPos; float ksGain, ksLp, ksDamp;
    uint32_t age;
} Voice;

typedef struct {
    double sr, tempo, beat, expected;
    int playing;
    float v[P_COUNT];
    Voice voices[VOICES];
    float *ksMemory;
    float *echoL, *echoR; int echoLen, echoPos; float echoLpL, echoLpR;
    int held[128]; float heldVel[128]; int heldCount;
    uint32_t clock, noise;
} Moire;

static float rnd(Moire *m) { // xorshift, -1..1
    m->noise ^= m->noise << 13; m->noise ^= m->noise >> 17; m->noise ^= m->noise << 5;
    return (float)(m->noise & 0xffffff) / 8388608.0f - 1.0f;
}

static float fallPerSample(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Moire *m = calloc(1, sizeof(Moire));
    if (!m) return NULL;
    m->sr = sample_rate;
    m->tempo = 120;
    m->noise = 0x9E3779B9u;
    m->ksMemory = calloc((size_t)VOICES * KS_LEN, sizeof(float));
    m->echoLen = (int)(sample_rate * 4);
    m->echoL = calloc((size_t)m->echoLen, sizeof(float));
    m->echoR = calloc((size_t)m->echoLen, sizeof(float));
    if (!m->ksMemory || !m->echoL || !m->echoR) { free(m->ksMemory); free(m->echoL); free(m->echoR); free(m); return NULL; }
    for (int i = 0; i < VOICES; i++) m->voices[i].ks = m->ksMemory + (size_t)i * KS_LEN;
    for (int i = 0; i < P_COUNT; i++) m->v[i] = params[i].def;
    return m;
}

static void destroy(PhaseInstance *self) {
    Moire *m = self;
    free(m->ksMemory); free(m->echoL); free(m->echoR); free(m);
}

static void reset(PhaseInstance *self) {
    Moire *m = self;
    for (int i = 0; i < VOICES; i++) m->voices[i].active = 0;
    memset(m->echoL, 0, sizeof(float) * (size_t)m->echoLen);
    memset(m->echoR, 0, sizeof(float) * (size_t)m->echoLen);
    m->heldCount = 0;
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Moire *m = self;
    if (index < P_COUNT) m->v[index] = value;
}

static void strikeNow(Moire *m, int pitch, float velocity);

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Moire *m = self;
    if (pitch < 0 || pitch > 127) return;
    int found = 0;
    for (int i = 0; i < m->heldCount; i++) if (m->held[i] == pitch) { m->heldVel[i] = velocity; found = 1; }
    if (!found && m->heldCount < 128) { m->held[m->heldCount] = pitch; m->heldVel[m->heldCount++] = velocity; }
    // A pressed key sounds at once (not at the spiral's next strike), unless the notes come from the scale.
    if (iv(m->v, P_PRESS) == 1 && iv(m->v, P_MODE) != 2) strikeNow(m, pitch, velocity);
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Moire *m = self;
    for (int i = 0; i < m->heldCount; i++)
        if (m->held[i] == pitch) { m->heldCount--; m->held[i] = m->held[m->heldCount]; m->heldVel[i] = m->heldVel[m->heldCount]; i--; }
}

static void all_notes_off(PhaseInstance *self) {
    Moire *m = self;
    m->heldCount = 0;
}

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    Moire *m = self;
    if (tempo > 1) m->tempo = tempo;
    m->playing = playing;
    if (playing) m->beat = beat;
}

// The notes seeds pick from, low to high, and how loud (the loudest held note). Returns how many.
static int pool(Moire *m, int *out, float *gain) {
    int mode = iv(m->v, P_MODE), octaves = iv(m->v, P_OCTAVES), n = 0;
    if (octaves < 1) octaves = 1;
    *gain = 1;
    if (mode != 2 && m->heldCount > 0) {
        float loud = 0;
        for (int i = 0; i < m->heldCount; i++) if (m->heldVel[i] > loud) loud = m->heldVel[i];
        *gain = 0.25f + 0.75f * loud;
        int sorted[128], c = m->heldCount;
        memcpy(sorted, m->held, sizeof(int) * (size_t)c);
        for (int i = 1; i < c; i++) for (int j = i; j > 0 && sorted[j - 1] > sorted[j]; j--) { int t = sorted[j]; sorted[j] = sorted[j - 1]; sorted[j - 1] = t; }
        for (int o = 0; o < octaves; o++)
            for (int i = 0; i < c && n < MAX_POOL; i++) if (sorted[i] + 12 * o <= 127) out[n++] = sorted[i] + 12 * o;
        return n;
    }
    if (mode == 1) return 0;
    int s = iv(m->v, P_SCALE); if (s < 0) s = 0; if (s > 11) s = 11;
    int root = iv(m->v, P_ROOT), low = iv(m->v, P_LOW);
    for (int p = low; p < low + 12 * octaves && p <= 127 && n < MAX_POOL; p++) {
        int d = ((p - root) % 12 + 12) % 12;
        for (int k = 0; scaleSteps[s][k] >= 0; k++) if (scaleSteps[s][k] == d) { out[n++] = p; break; }
    }
    return n;
}

static int pickIndex(const Geo *g, int map, int i, int count) {
    float f;
    if (map == 1) f = (float)seedTurn(g, i);
    else if (map == 2) f = (float)(i % 13) / 13.0f;
    else f = seedRadius(g, i);
    int k = (int)(f * count);
    return k < 0 ? 0 : k >= count ? count - 1 : k;
}

static void strike(Moire *m, int pitch, float vel, float x, int delay) {
    Voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (!m->voices[i].active) v = &m->voices[i];
    if (!v) { v = &m->voices[0]; for (int i = 1; i < VOICES; i++) if (m->voices[i].age < v->age) v = &m->voices[i]; }
    const double sr = m->sr;
    const float tone = m->v[P_TONE], decay = m->v[P_DECAY];
    double f = 440.0 * pow(2.0, (pitch - 69) / 12.0);
    int timbre = iv(m->v, P_TIMBRE);
    v->active = 1;
    v->delay = delay;
    v->timbre = timbre;
    v->vel = vel;
    v->age = ++m->clock;
    v->ph = v->ph2 = 0;
    v->inc = f / sr;
    v->env = 1;
    v->attack = timbre == 3 ? 0 : 1;
    v->attackStep = 1.0f / (float)(0.025 * sr);
    v->envMul = fallPerSample(sr, decay);
    float pan = 0.5f + 0.5f * x * m->v[P_WIDTH];
    v->panL = cosf(pan * (float)M_PI_2);
    v->panR = sinf(pan * (float)M_PI_2);
    switch (timbre) {
    case 0: // glass: FM, bright at the strike
        v->inc2 = f * 3.5 / sr;
        v->index = (0.6f + 5.0f * tone) * (0.4f + 0.6f * vel);
        v->mod = 1;
        v->modMul = fallPerSample(sr, 0.08f + 0.5f * decay * (0.3f + tone));
        break;
    case 1: { // pluck: Karplus-Strong
        double d = sr / f - 0.5;
        if (d > KS_LEN - 2) d = KS_LEN - 2;
        if (d < 2) d = 2;
        v->ksDelay = d;
        v->ksGain = fallPerSample(sr, decay); // every sample goes round the loop, so this is per sample
        v->ksDamp = 0.6f * tone;
        v->ksLp = 0;
        int len = (int)d + 2;
        float lp = 0;
        for (int i = 0; i < KS_LEN; i++) v->ks[i] = 0;
        for (int i = 0; i < len; i++) { lp += (0.35f + 0.65f * tone) * (rnd(m) - lp); v->ks[i] = lp * vel; }
        v->ksPos = len; // the noise is the period just written
        break;
    }
    case 2: // mallet: a sine and its ringing 4th partial, with a click
        v->inc2 = f * 3.99 / sr;
        v->partial = 0.25f + 0.6f * tone;
        v->partialMul = fallPerSample(sr, 0.04f + 0.25f * decay);
        break;
    default: // soft: sine and octave, a slow swell
        v->inc2 = f * 2 / sr;
        v->partial = 0.15f + 0.35f * tone;
        break;
    }
}

static void voices(Moire *m, float *left, float *right, uint32_t frames) {
    for (int vi = 0; vi < VOICES; vi++) {
        Voice *v = &m->voices[vi];
        if (!v->active) continue;
        for (uint32_t n = 0; n < frames; n++) {
            if (v->delay > 0) { v->delay--; continue; }
            float s;
            switch (v->timbre) {
            case 0: {
                float mod = sinf((float)(TWO_PI * v->ph2)) * v->index * (0.1f + 0.9f * v->mod);
                s = sinf((float)(TWO_PI * v->ph) + mod);
                v->mod *= v->modMul;
                v->ph2 += v->inc2; if (v->ph2 >= 1) v->ph2 -= 1;
                break;
            }
            case 1: {
                // Read the line one period back, damp, write it back in.
                double rp = v->ksPos - v->ksDelay;
                while (rp < 0) rp += KS_LEN;
                int i0 = (int)rp; float fr = (float)(rp - i0);
                int i1 = (i0 + 1) % KS_LEN;
                float y = v->ks[i0] + (v->ks[i1] - v->ks[i0]) * fr;
                // The classic two-point average, with some of the raw sample kept for brightness.
                float avg = 0.5f * (y + v->ksLp);
                v->ksLp = y;
                v->ks[v->ksPos] = (avg + v->ksDamp * (y - avg)) * v->ksGain;
                v->ksPos = (v->ksPos + 1) % KS_LEN;
                s = y * 4.0f;
                break;
            }
            case 2: {
                s = sinf((float)(TWO_PI * v->ph)) + v->partial * sinf((float)(TWO_PI * v->ph2));
                v->partial *= v->partialMul;
                v->ph2 += v->inc2; if (v->ph2 >= 1) v->ph2 -= 1;
                break;
            }
            default: {
                s = sinf((float)(TWO_PI * v->ph)) + v->partial * sinf((float)(TWO_PI * v->ph2));
                v->ph2 += v->inc2; if (v->ph2 >= 1) v->ph2 -= 1;
                if (v->attack < 1) { v->attack += v->attackStep; if (v->attack > 1) v->attack = 1; }
                break;
            }
            }
            v->ph += v->inc; if (v->ph >= 1) v->ph -= 1;
            float a = (v->timbre == 1 ? 1.0f : v->env * v->attack) * v->vel;
            if (v->timbre != 1) v->env *= v->envMul;
            left[n] += s * a * v->panL;
            right[n] += s * a * v->panR;
        }
        float level = v->timbre == 1 ? fabsf(v->ks[(v->ksPos + KS_LEN - 1) % KS_LEN]) + fabsf(v->ksLp) : v->env;
        if (v->delay <= 0 && level < 1e-4f && (v->timbre != 3 || v->attack >= 1)) v->active = 0;
    }
}

// Plays the seeds the arms pass in [b0, b1), `bps` beats per sample.
static void sequence(Moire *m, double b0, double b1, double bps, uint32_t frames) {
    Geo g; geo(m->v, &g);
    int notes[MAX_POOL];
    float gain;
    int count = pool(m, notes, &gain);
    if (count == 0) return;
    const int map = iv(m->v, P_MAP);
    const float thr = threshold(&g), accent = m->v[P_ACCENT];
    if (g.density <= 0) return;
    // Points to test: each grid line in the block (quantized), or the block itself (free).
    double points[64]; int np = 0;
    if (g.q > 0) {
        double gl = ceil(b0 / g.q - 1e-9) * g.q;
        for (; gl < b1 - 1e-12 && np < 64; gl += g.q) points[np++] = gl;
    } else {
        points[np++] = b0;
    }
    for (int pi = 0; pi < np; pi++) {
        double at = points[pi];
        double h = g.q > 0 ? g.q / (2 * g.cycle) : 0;
        if (h > 0.5) h = 0.5;
        for (int k = 0; k < g.arms; k++) {
            double a = armTurn(&g, k, at);
            double span = g.q > 0 ? 2 * h : (b1 - b0) / g.cycle;
            double start = g.q > 0 ? a - h : a;
            for (int i = 0; i < g.n; i++) {
                double d = frac(seedTurn(&g, i) - start);
                if (d >= span) continue;
                double when = g.q > 0 ? at : b0 + d * g.cycle;
                float c = coincidence(&g, i, when);
                if (c < thr) continue;
                float strength = thr < 1 ? (c - thr) / (1 - thr) : 1;
                float vel = (1.0f - accent * (1.0f - strength)) * (0.85f - 0.25f * seedRadius(&g, i));
                float x, y; place(seedTurn(&g, i), seedRadius(&g, i), &x, &y);
                int delay = (int)((when - b0) / bps);
                if (delay < 0) delay = 0;
                if (delay >= (int)frames) delay = (int)frames - 1;
                strike(m, notes[pickIndex(&g, map, i, count)], vel * gain, x, delay);
            }
        }
    }
}

// A key's own strike: where the first arm points now, further out the higher the note.
static void strikeNow(Moire *m, int pitch, float velocity) {
    Geo g; geo(m->v, &g);
    double beat = m->playing ? m->beat : m->expected;
    int low = iv(m->v, P_LOW), octaves = iv(m->v, P_OCTAVES);
    if (octaves < 1) octaves = 1;
    float r = (float)(pitch - low) / (12.0f * octaves);
    r = r < 0.05f ? 0.05f : r > 1 ? 1 : r;
    float x, y; place(armTurn(&g, 0, beat), r, &x, &y);
    strike(m, pitch, 0.25f + 0.75f * velocity, x, 0);
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Moire *m = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const double bps = m->tempo / 60.0 / m->sr;
    const double span = bps * frames;
    // Runs while the song plays, or on its own clock while notes are held with the song stopped.
    int running = m->playing || m->heldCount > 0;
    if (running) {
        double b0 = m->playing ? m->beat : m->expected;
        // Only what falls in this block plays: after a jump (seek, loop) it carries on from the
        // new place without playing what was skipped, and the first beat after Play sounds.
        sequence(m, b0, b0 + span, bps, frames);
        m->expected = b0 + span;
    }
    voices(m, left, right, frames);

    // Ping-pong echo, a dotted eighth, darkening as it repeats.
    const float mix = m->v[P_ECHO];
    int dt = (int)(0.75 * 60.0 / m->tempo * m->sr);
    if (dt >= m->echoLen) dt = m->echoLen - 1;
    if (dt < 1) dt = 1;
    const float fb = 0.45f, gain = powf(10.0f, m->v[P_LEVEL] / 20.0f);
    for (uint32_t n = 0; n < frames; n++) {
        int rp = m->echoPos - dt; if (rp < 0) rp += m->echoLen;
        float dl = m->echoL[rp], dr = m->echoR[rp];
        m->echoLpL += 0.45f * (dl - m->echoLpL);
        m->echoLpR += 0.45f * (dr - m->echoLpR);
        float inL = left[n], inR = right[n];
        // Mono into the left line; each line feeds the other.
        m->echoL[m->echoPos] = (inL + inR) * 0.5f + m->echoLpR * fb;
        m->echoR[m->echoPos] = m->echoLpL * fb;
        if (fabsf(m->echoL[m->echoPos]) < 1e-15f) m->echoL[m->echoPos] = 0;
        if (fabsf(m->echoR[m->echoPos]) < 1e-15f) m->echoR[m->echoPos] = 0;
        m->echoPos = (m->echoPos + 1) % m->echoLen;
        left[n] = (inL + dl * mix) * gain;
        right[n] = (inR + dr * mix) * gain;
    }
}

// MARK: Picture

static uint32_t push(PhaseDrawItem *items, uint32_t n, uint32_t max, uint32_t kind, float x, float y, float x2, float y2,
                     float size, float hue, float alpha) {
    if (n >= max) return n;
    items[n] = (PhaseDrawItem){ kind, x, y, x2, y2, size, hue, alpha };
    return n + 1;
}

static uint32_t draw(const float *v, double beat, int32_t playing, PhaseDrawItem *items, uint32_t max) {
    (void)playing;
    Geo g; geo(v, &g);
    uint32_t n = 0;
    const float thr = threshold(&g);
    const float dot = 0.34f / sqrtf((float)g.n) + 0.006f;
    // Guides: the rim and two inner rings.
    for (int r = 1; r <= 3; r++) n = push(items, n, max, PHASE_DRAW_RING, 0, 0, r / 3.0f, 0, 0.004f, -1, 0.07f);
    // The second spiral: outlines, turned against the first.
    for (int i = 0; i < g.n; i++) {
        float x, y; place(seedTurn(&g, i) + offsetTurns(&g, i, beat), seedRadius(&g, i), &x, &y);
        n = push(items, n, max, PHASE_DRAW_RING, x, y, dot * 1.15f, 0, 0.004f, -1, 0.22f);
    }
    // Arms.
    for (int k = 0; k < g.arms; k++) {
        float x, y; place(armTurn(&g, k, beat), 1.04f, &x, &y);
        n = push(items, n, max, PHASE_DRAW_LINE, 0, 0, x, y, 0.006f, -1, 0.5f);
    }
    // Seeds: lit where the spirals coincide, glowing just after an arm plays them.
    for (int i = 0; i < g.n; i++) {
        float r = seedRadius(&g, i), x, y;
        place(seedTurn(&g, i), r, &x, &y);
        float c = coincidence(&g, i, beat);
        int on = g.density > 0 && c >= thr;
        float hue = (float)fmod(0.52 + 0.42 * r, 1.0);
        n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, dot, on ? hue : -1, on ? 0.45f + 0.5f * c : 0.16f);
        if (!on) continue;
        // Beats since the nearest arm last passed this seed.
        double since = 1e9;
        for (int k = 0; k < g.arms; k++) {
            double s = frac(armTurn(&g, k, beat) - seedTurn(&g, i)) * g.cycle;
            if (s < since) since = s;
        }
        if (since < 0.75) {
            float life = 1.0f - (float)(since / 0.75);
            n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, dot * (1.4f + 1.6f * life), 0.11f, 0.85f * life * life);
        }
    }
    return n;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.phyllotaxis",
    .name = "Phyllotaxis Moiré",
    .vendor = "Phase",
    .version = "1.0.0",
    .description = "Sequencer: two sunflower spirals turn against each other; arms sweep in time and play seeds where they line up",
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
    .set_transport = set_transport,
    .param_groups = groups,
    .draw = draw,
};

PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t index) {
    return index == 0 ? &descriptor : NULL;
}
