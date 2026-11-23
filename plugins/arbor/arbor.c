// Arborescence: a Phase instrument plugin after Xenakis's arborescences (Evryali, Erikhthon,
// Mists), trees of glissandi drawn on paper and played by orchestras.
//
// Every cycle a tree grows. A trunk line slides from the root pitch, then at each node it splits:
// the line carries on and, by chance, a branch sprouts and slides away from it. After as many
// levels as the depth, the cycle starts over with a new tree. Like Xenakis, it can turn the tree
// over: inverted (upside down in pitch), retrograde (backwards in time, so the branches converge
// into the trunk) or both. Node pitches can snap to the notes the track holds or to a scale.
//
// Everything follows from the transport position, so the picture (draw) shows exactly what plays.
//
// Build: make -C sdk SRC=../plugins PLUGINS=arbor

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VOICES 48
#define MAX_DEPTH 5
#define TWO_PI 6.283185307179586

enum {
    P_CYCLE, P_DEPTH, P_BRANCH, P_SPREAD, P_SHAPE, P_TRANSFORM, P_SEED,
    P_MODE, P_ROOT, P_NODES, P_SCALE,
    P_TIMBRE, P_ATTACK, P_RELEASE, P_TONE, P_WIDTH, P_LEVEL,
    P_COUNT
};

static const char *const cycles[] = { "1 bar", "2 bars", "4 bars", "8 bars", "16 bars" };
static const double cycleBeats[] = { 4, 8, 16, 32, 64 };
static const char *const shapes[] = { "random", "mirror", "fan" };
static const char *const transforms[] = { "none", "invert", "retrograde", "retro-invert", "alternate", "cycle", "random" };
static const char *const modes[] = { "auto", "held", "free" };
static const char *const nodeSnaps[] = { "free", "held", "scale" };
static const char *const scaleNames[] = { "chromatic", "major", "minor", "whole tone", "pentatonic", "octatonic" };
static const int scaleSteps[][13] = {
    { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, -1 }, { 0, 2, 4, 5, 7, 9, 11, -1 }, { 0, 2, 3, 5, 7, 8, 10, -1 },
    { 0, 2, 4, 6, 8, 10, -1 }, { 0, 2, 4, 7, 9, -1 }, { 0, 1, 3, 4, 6, 7, 9, 10, -1 },
};
static const char *const timbres[] = { "brass", "strings", "voice", "sine" };

#define MAIN PHASE_PARAM_MAIN
static const PhaseParam params[P_COUNT] = {
    [P_CYCLE]     = { "cycle", "Cycle", "", 0, 4, 2, 1, MAIN, cycles, "How long one tree takes to grow" },
    [P_DEPTH]     = { "depth", "Depth", "", 1, MAX_DEPTH, 4, 1, MAIN, NULL, "Levels of branching" },
    [P_BRANCH]    = { "branching", "Branching", "", 0, 1, 0.7f, 0, MAIN, NULL, "Chance a node sprouts a branch" },
    [P_SPREAD]    = { "spread", "Spread", "st", 0, 24, 7, 0, MAIN, NULL, "How far a line slides over one level" },
    [P_SHAPE]     = { "shape", "Shape", "", 0, 2, 0, 1, MAIN, shapes, "random: each line its own way; mirror: a branch is its line upside down; fan: lines open upwards, branches downwards" },
    [P_TRANSFORM] = { "transform", "Transform", "", 0, 6, 5, 1, MAIN, transforms, "Turns the tree over: upside down (invert), backwards so branches converge (retrograde), both; or from cycle to cycle: alternate original and inverted, cycle through all four, or at random" },
    [P_SEED]      = { "seed", "Seed", "", 0, 99, 0, 1, 0, NULL, "Another forest" },
    [P_MODE]      = { "mode", "Notes", "", 0, 2, 0, 1, 0, modes, "auto: rooted on the lowest held note while there is one; held: plays only while notes are held; free: ignores notes" },
    [P_ROOT]      = { "root", "Root", "", 24, 96, 50, 1, 0, NULL, "Where the trunk starts (MIDI number) when no note roots it" },
    [P_NODES]     = { "nodes", "Nodes on", "", 0, 2, 0, 1, MAIN, nodeSnaps, "Where the nodes land: anywhere, on the held notes, or on the scale" },
    [P_SCALE]     = { "scale", "Scale", "", 0, 5, 5, 1, 0, scaleNames, "For nodes on the scale, built on the root" },
    [P_TIMBRE]    = { "timbre", "Timbre", "", 0, 3, 1, 1, MAIN, timbres, NULL },
    [P_ATTACK]    = { "attack", "Attack", "s", 0.005f, 3, 0.15f, 0, PHASE_PARAM_LOG, NULL, NULL },
    [P_RELEASE]   = { "release", "Release", "s", 0.02f, 6, 0.8f, 0, PHASE_PARAM_LOG | MAIN, NULL, NULL },
    [P_TONE]      = { "tone", "Tone", "", 0, 1, 0.45f, 0, 0, NULL, "Brightness" },
    [P_WIDTH]     = { "width", "Width", "", 0, 1, 0.8f, 0, 0, NULL, "Spreads the lines across the stereo field, low left and high right" },
    [P_LEVEL]     = { "level", "Level", "dB", -36, 6, -10, 0, 0, NULL, NULL },
};

static const char *const groups[P_COUNT] = {
    "Tree", "Tree", "Tree", "Tree", "Tree", "Tree", "Tree",
    "Pitch", "Pitch", "Pitch", "Pitch",
    "Sound", "Sound", "Sound", "Sound", "Sound", "Sound",
};

static int iv(const float *v, int p) { return (int)lrintf(v[p]); }
static int clampi(int x, int lo, int hi) { return x < lo ? lo : x > hi ? hi : x; }

static uint32_t hash(uint32_t x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}
static float uh(uint32_t a, uint32_t b, uint32_t c) {
    return (float)(hash(a * 0x9E3779B1U ^ hash(b * 0x85EBCA77U ^ hash(c))) >> 8) / 16777216.0f;
}

// MARK: The tree (shared by playing and drawing)

typedef struct {
    double cycle, seg;      // beats per tree, per level
    int depth, shape, nodes, scale;
    float branch, spread, root;
    uint32_t seed, tree;    // which tree: seed and cycle number
    int invert, retro;
    int held[128], heldCount;
} Tree;

static void tree(const float *v, int64_t c, float root, const int *held, int heldCount, Tree *t) {
    t->cycle = cycleBeats[clampi(iv(v, P_CYCLE), 0, 4)];
    t->depth = clampi(iv(v, P_DEPTH), 1, MAX_DEPTH);
    t->seg = t->cycle / (t->depth + 1);
    t->branch = v[P_BRANCH];
    t->spread = v[P_SPREAD];
    t->shape = clampi(iv(v, P_SHAPE), 0, 2);
    t->nodes = clampi(iv(v, P_NODES), 0, 2);
    t->scale = clampi(iv(v, P_SCALE), 0, 5);
    t->root = root;
    t->seed = (uint32_t)clampi(iv(v, P_SEED), 0, 99) * 9973u + 17;
    t->tree = (uint32_t)(c & 0xffffffff);
    int form;
    switch (clampi(iv(v, P_TRANSFORM), 0, 6)) {
    case 1: case 2: case 3: form = iv(v, P_TRANSFORM); break;
    case 4: form = (int)(c & 1); break;
    case 5: form = (int)(c & 3); break;
    case 6: form = (int)(hash(t->seed ^ t->tree) & 3); break;
    default: form = 0; break;
    }
    t->invert = form == 1 || form == 3;
    t->retro = form >= 2;
    t->heldCount = heldCount < 128 ? heldCount : 128;
    if (t->heldCount > 0) memcpy(t->held, held, sizeof(int) * (size_t)t->heldCount);
}

static int exists(const Tree *t, int l, int k) {
    for (; l > 0; l--, k >>= 1)
        if ((k & 1) && uh(t->seed ^ t->tree, (uint32_t)l, (uint32_t)k) >= t->branch) return 0;
    return 1;
}

// How far line (l, k) slides over its level, before snapping or turning over.
static float offset(const Tree *t, int l, int k) {
    float u = uh(t->seed ^ t->tree, (uint32_t)(l + 16), (uint32_t)k);
    if (l == 0) return t->spread * (u - 0.5f);
    switch (t->shape) {
    case 1: { // mirror: siblings slide the same distance opposite ways
        float o = t->spread * (2 * uh(t->seed ^ t->tree, (uint32_t)(l + 16), (uint32_t)(k & ~1)) - 1);
        return k & 1 ? -o : o;
    }
    case 2: // fan: the line climbs, the branch falls
        return (k & 1 ? -1.0f : 1.0f) * t->spread * (0.4f + 0.6f * u);
    default:
        return t->spread * (2 * u - 1);
    }
}

// The raw pitch where line (l, k) ends: its parent's end plus its own slide.
static float rawEnd(const Tree *t, int l, int k) {
    float p = t->root;
    for (int i = 0; i <= l; i++) p += offset(t, i, k >> (l - i));
    return p;
}

static float snap(const Tree *t, float p) {
    if (t->nodes == 1 && t->heldCount > 0) {
        float best = p, gap = 1e9f;
        for (int i = 0; i < t->heldCount; i++)
            for (int o = -5; o <= 5; o++) {
                float q = (float)(t->held[i] + 12 * o);
                if (fabsf(q - p) < gap) { gap = fabsf(q - p); best = q; }
            }
        return best;
    }
    if (t->nodes == 2) {
        int base = (int)floorf(p), rootPc = ((int)lrintf(t->root) % 12 + 12) % 12;
        float best = p, gap = 1e9f;
        for (int q = base - 2; q <= base + 3; q++) {
            int d = ((q - rootPc) % 12 + 12) % 12;
            for (int s = 0; scaleSteps[t->scale][s] >= 0; s++)
                if (scaleSteps[t->scale][s] == d && fabsf((float)q - p) < gap) { gap = fabsf((float)q - p); best = (float)q; }
        }
        return best;
    }
    return p;
}

// A raw pitch as it sounds: turned over if inverted, kept in range, snapped.
static float sound(const Tree *t, float raw) {
    float p = t->invert ? 2 * t->root - raw : raw;
    for (int i = 0; i < 4 && (p < 24 || p > 108); i++) p = p < 24 ? 48 - p : 216 - p;
    return snap(t, p < 24 ? 24 : p > 108 ? 108 : p);
}

// Where line (l, k) starts and ends, in pitch.
static void span(const Tree *t, int l, int k, float *from, float *to) {
    *from = l == 0 ? sound(t, t->root) : sound(t, rawEnd(t, l - 1, k >> 1));
    *to = sound(t, rawEnd(t, l, k));
}

// The pitch of the line that sprouts at (l0, k0), `tau` beats into the tree (as played).
static float lineAt(const Tree *t, int l0, int k0, double tau) {
    if (t->retro) tau = t->cycle - tau;
    double pos = tau / t->seg;
    int l = clampi((int)floor(pos), l0, t->depth);
    float frac = (float)(pos - l);
    frac = frac < 0 ? 0 : frac > 1 ? 1 : frac;
    float a, b;
    span(t, l, k0 << (l - l0), &a, &b);
    return a + (b - a) * frac;
}

// When the line from (l0, k0) sounds, in beats into the tree.
static void lineTimes(const Tree *t, int l0, double *on, double *off) {
    if (t->retro) { *on = 0; *off = t->cycle - l0 * t->seg; }
    else { *on = l0 * t->seg; *off = t->cycle; }
}

// Lines sprout at the root and wherever a branch (odd k) does.
static int sprouts(const Tree *t, int l, int k) { return (l == 0 || (k & 1)) && exists(t, l, k); }

// MARK: Sound

typedef struct {
    int active, released, delay;
    Tree tree;
    int l0, k0;
    double start;          // the tree's first beat
    double on, off;        // beats into the tree
    double ph, ph2;
    float env, attackStep, releaseMul, vel, panL, panR;
    float s1, s2, f1, f2, g1, g2;  // filter states
    float pitch;
    uint32_t age;
} Voice;

typedef struct {
    double sr, tempo, beat, expected, block;  // block: the beat this block starts on
    int playing, wasRunning;
    float v[P_COUNT];
    Voice voices[VOICES];
    int held[128]; float heldVel[128]; int heldCount;
    uint32_t clock;
} Arbor;

static float fallPerSample(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Arbor *a = calloc(1, sizeof(Arbor));
    if (!a) return NULL;
    a->sr = sample_rate;
    a->tempo = 120;
    for (int i = 0; i < P_COUNT; i++) a->v[i] = params[i].def;
    return a;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) {
    Arbor *a = self;
    for (int i = 0; i < VOICES; i++) a->voices[i].active = 0;
    a->heldCount = 0;
    a->wasRunning = 0;
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Arbor *a = self;
    if (index < P_COUNT) a->v[index] = value;
}

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Arbor *a = self;
    if (pitch < 0 || pitch > 127) return;
    for (int i = 0; i < a->heldCount; i++) if (a->held[i] == pitch) { a->heldVel[i] = velocity; return; }
    if (a->heldCount < 128) { a->held[a->heldCount] = pitch; a->heldVel[a->heldCount++] = velocity; }
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Arbor *a = self;
    for (int i = 0; i < a->heldCount; i++)
        if (a->held[i] == pitch) { a->heldCount--; a->held[i] = a->held[a->heldCount]; a->heldVel[i] = a->heldVel[a->heldCount]; i--; }
}

static void all_notes_off(PhaseInstance *self) { ((Arbor *)self)->heldCount = 0; }

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    Arbor *a = self;
    if (tempo > 1) a->tempo = tempo;
    a->playing = playing;
    if (playing) a->beat = beat;
}

static float hz(float pitch) { return 440.0f * powf(2.0f, (pitch - 69) / 12.0f); }

static float blep(double t, double dt) {
    if (t < dt) { t /= dt; return (float)(t + t - t * t - 1); }
    if (t > 1 - dt) { t = (t - 1) / dt; return (float)(t * t + t + t + 1); }
    return 0;
}

// One step of a state-variable filter (Simper's): returns the band (band = 1) or low output.
static float svf(float x, float g, float k, float *ic1, float *ic2, int band) {
    float a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2;
    float v3 = x - *ic2, v1 = a1 * *ic1 + a2 * v3, v2 = *ic2 + a2 * *ic1 + a3 * v3;
    *ic1 = 2 * v1 - *ic1; *ic2 = 2 * v2 - *ic2;
    if (fabsf(*ic1) < 1e-15f) *ic1 = 0;
    if (fabsf(*ic2) < 1e-15f) *ic2 = 0;
    return band ? v1 : v2;
}

// Evens out the timbres' loudness.
static const float loudness[4] = { 1, 1.1f, 0.75f, 0.85f };

static void begin(Arbor *a, const Tree *t, int l, int k, double treeStart, int delay, float gain) {
    Voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (!a->voices[i].active) v = &a->voices[i];
    if (!v) { v = &a->voices[0]; for (int i = 1; i < VOICES; i++) if (a->voices[i].age < v->age) v = &a->voices[i]; }
    memset(v, 0, sizeof(Voice));
    v->active = 1;
    v->delay = delay;
    v->tree = *t;
    v->l0 = l; v->k0 = k;
    v->start = treeStart;
    lineTimes(t, l, &v->on, &v->off);
    v->age = ++a->clock;
    v->ph2 = 0.37;
    v->attackStep = 1.0f / (float)(a->v[P_ATTACK] * a->sr);
    v->releaseMul = fallPerSample(a->sr, a->v[P_RELEASE]);
    v->vel = (1.0f - 0.09f * l) * gain * loudness[clampi(iv(a->v, P_TIMBRE), 0, 3)];
    v->pitch = lineAt(t, l, k, v->on);
    float pan = 0.5f + 0.5f * a->v[P_WIDTH] * (v->pitch - t->root) / 24.0f;
    pan = pan < 0.05f ? 0.05f : pan > 0.95f ? 0.95f : pan;
    v->panL = cosf(pan * (float)M_PI_2);
    v->panR = sinf(pan * (float)M_PI_2);
}

static void voices(Arbor *a, float *left, float *right, uint32_t frames) {
    const int timbre = clampi(iv(a->v, P_TIMBRE), 0, 3);
    const float tone = a->v[P_TONE];
    const double bps = a->tempo / 60.0 / a->sr;
    for (int vi = 0; vi < VOICES; vi++) {
        Voice *v = &a->voices[vi];
        if (!v->active) continue;
        // The line's pitch at the ends of the block; it slides linearly in between.
        int startAt = v->delay > 0 ? v->delay : 0;
        double tau0 = a->block + startAt * bps - v->start, tau1 = a->block + frames * bps - v->start;
        float p0 = lineAt(&v->tree, v->l0, v->k0, tau0 < v->on ? v->on : tau0 > v->off ? v->off : tau0);
        float p1 = lineAt(&v->tree, v->l0, v->k0, tau1 < v->on ? v->on : tau1 > v->off ? v->off : tau1);
        float f0 = hz(p0), f1 = hz(p1);
        // Filters: brightness follows pitch.
        float cutoff = (f0 + f1) * 0.5f * (timbre == 0 ? 2 + 10 * tone : 3 + 8 * tone);
        if (cutoff > a->sr * 0.42f) cutoff = (float)(a->sr * 0.42f);
        float g = tanf((float)M_PI * cutoff / (float)a->sr);
        float gf1 = tanf((float)M_PI * 730 / (float)a->sr), gf2 = tanf((float)M_PI * 1150 / (float)a->sr);
        for (uint32_t n = 0; n < frames; n++) {
            if (v->delay > 0) { v->delay--; continue; }
            float x = (float)(n - startAt) / (float)(frames - startAt);
            float f = f0 + (f1 - f0) * x;
            double inc = f / a->sr;
            float s;
            switch (timbre) {
            case 0: { // brass: a saw opening up with the attack
                s = (float)(2 * v->ph - 1) - blep(v->ph, inc);
                float gb = g * (1 + 1.5f * (1 - v->env));
                if (gb > 3) gb = 3;
                s = svf(s, gb, 1.2f, &v->s1, &v->s2, 0);
                break;
            }
            case 1: { // strings: two saws a few cents apart
                double inc2 = inc * 1.0046;
                s = (float)(2 * v->ph - 1) - blep(v->ph, inc) + (float)(2 * v->ph2 - 1) - blep(v->ph2, inc2);
                s = 0.6f * svf(s, g, 1.4f, &v->s1, &v->s2, 0);
                v->ph2 += inc2; if (v->ph2 >= 1) v->ph2 -= 1;
                break;
            }
            case 2: { // voice: a saw through two vowel formants
                float saw = (float)(2 * v->ph - 1) - blep(v->ph, inc);
                s = 1.4f * svf(saw, gf1, 0.25f, &v->f1, &v->f2, 1) + 0.9f * svf(saw, gf2, 0.3f, &v->g1, &v->g2, 1);
                s = s * (0.6f + 0.4f * tone) + 0.2f * saw * tone;
                break;
            }
            default:
                s = sinf((float)(TWO_PI * v->ph)) + 0.1f * tone * sinf((float)(3 * TWO_PI * v->ph));
                break;
            }
            v->ph += inc; if (v->ph >= 1) v->ph -= 1;
            double tau = tau0 + (n - startAt) * bps;
            if (!v->released && tau >= v->off) v->released = 1;
            if (v->released) v->env *= v->releaseMul;
            else if (v->env < 1) { v->env += v->attackStep; if (v->env > 1) v->env = 1; }
            float out = s * v->env * v->vel * 0.3f;
            left[n] += out * v->panL;
            right[n] += out * v->panR;
        }
        v->pitch = p1;
        if (v->released && v->env < 1e-4f) v->active = 0;
    }
}

// The root and held notes the trees grow from. Returns 0 when it shouldn't play.
static int roots(Arbor *a, float *root, float *gain) {
    const int mode = clampi(iv(a->v, P_MODE), 0, 2);
    *root = a->v[P_ROOT];
    *gain = 1;
    if (mode == 2 || a->heldCount == 0) return mode != 1;
    int lowest = 127; float loud = 0;
    for (int i = 0; i < a->heldCount; i++) { if (a->held[i] < lowest) lowest = a->held[i]; if (a->heldVel[i] > loud) loud = a->heldVel[i]; }
    *root = (float)lowest;
    *gain = 0.25f + 0.75f * loud;
    return 1;
}

// Starts the lines that sprout in [b0, b1).
static void sequence(Arbor *a, double b0, double b1, double bps, uint32_t frames) {
    float root, gain;
    if (!roots(a, &root, &gain)) return;
    const int mode = clampi(iv(a->v, P_MODE), 0, 2);
    const int heldCount = mode == 2 ? 0 : a->heldCount;
    const double cycle = cycleBeats[clampi(iv(a->v, P_CYCLE), 0, 4)];
    for (int64_t c = (int64_t)floor(b0 / cycle); (double)c * cycle < b1; c++) {
        Tree t;
        tree(a->v, c, root, a->held, heldCount, &t);
        double start = (double)c * cycle;
        for (int l = 0; l <= t.depth; l++)
            for (int k = 0; k < 1 << l; k++) {
                if (!sprouts(&t, l, k)) continue;
                double on, off;
                lineTimes(&t, l, &on, &off);
                double at = start + on;
                if (at < b0 || at >= b1) continue;
                begin(a, &t, l, k, start, clampi((int)((at - b0) / bps), 0, (int)frames - 1), gain);
            }
    }
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Arbor *a = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const double bps = a->tempo / 60.0 / a->sr;
    const double span = bps * frames;
    int running = a->playing || a->heldCount > 0;
    a->block = a->playing ? a->beat : a->expected;
    if (running) {
        double b0 = a->block;
        // After a jump (seek, loop), lines from elsewhere fade out.
        if (!a->wasRunning || fabs(b0 - a->expected) >= 0.05) for (int i = 0; i < VOICES; i++) a->voices[i].released = 1;
        sequence(a, b0, b0 + span, bps, frames);
        a->expected = b0 + span;
    } else {
        for (int i = 0; i < VOICES; i++) a->voices[i].released = 1;
    }
    a->wasRunning = running;
    voices(a, left, right, frames);
    const float gain = powf(10.0f, a->v[P_LEVEL] / 20.0f);
    for (uint32_t n = 0; n < frames; n++) { left[n] *= gain; right[n] *= gain; }
}

// MARK: Picture

static uint32_t push(PhaseDrawItem *items, uint32_t n, uint32_t max, uint32_t kind, float x, float y, float x2, float y2,
                     float size, float hue, float alpha) {
    if (n >= max) return n;
    items[n] = (PhaseDrawItem){ kind, x, y, x2, y2, size, hue, alpha };
    return n + 1;
}

// The tree grows out from the centre: distance is time through the cycle, the angle is pitch away
// from the root (higher to the right).
static void at(const Tree *t, double tau, float pitch, float *x, float *y) {
    float r = 0.1f + 0.86f * (float)(tau / t->cycle);
    float reach = fmaxf(12, t->spread * (t->depth + 1) * 0.75f);
    float a = (pitch - t->root) / reach * 2.4f;
    a = a < -2.9f ? -2.9f : a > 2.9f ? 2.9f : a;
    *x = r * sinf(a);
    *y = r * cosf(a);
}

static uint32_t draw(const float *v, double beat, int32_t playing, PhaseDrawItem *items, uint32_t max) {
    (void)playing;
    const double cycle = cycleBeats[clampi(iv(v, P_CYCLE), 0, 4)];
    const int64_t c = (int64_t)floor(beat / cycle);
    const double now = beat - (double)c * cycle;
    Tree t;
    tree(v, c, v[P_ROOT], NULL, 0, &t);
    uint32_t n = 0;
    for (int r = 1; r <= t.depth + 1; r++)
        n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.1f + 0.86f * (float)r / (t.depth + 1), 0, 0.003f, -1, 0.07f);
    // Every line of this tree, piece by piece: grown (played) bright, still to come faint.
    const int pieces = 8;
    for (int l = 0; l <= t.depth; l++)
        for (int k = 0; k < 1 << l; k++) {
            if (!sprouts(&t, l, k)) continue;
            double on, off;
            lineTimes(&t, l, &on, &off);
            float hue = (float)fmod(0.55 + 0.09 * l + (t.invert ? 0.45 : 0), 1.0);
            int steps = (int)((off - on) / t.seg * pieces + 0.5);
            if (steps < 1) steps = 1;
            for (int i = 0; i < steps; i++) {
                double ta = on + (off - on) * i / steps, tb = on + (off - on) * (i + 1) / steps;
                float x0, y0, x1, y1;
                at(&t, ta, lineAt(&t, l, k, ta), &x0, &y0);
                at(&t, tb, lineAt(&t, l, k, tb), &x1, &y1);
                int grown = tb <= now;
                n = push(items, n, max, PHASE_DRAW_LINE, x0, y0, x1, y1, grown ? 0.007f - 0.0008f * l : 0.003f, hue, grown ? 0.85f : 0.16f);
            }
            if (on <= now && now < off) {
                float x, y;
                at(&t, now, lineAt(&t, l, k, now), &x, &y);
                n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, 0.02f, 0.11f, 0.95f);
            }
        }
    // The growth front.
    n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.1f + 0.86f * (float)(now / cycle), 0, 0.004f, -1, 0.3f);
    return n;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.arbor",
    .name = "Arborescence",
    .vendor = "Phase",
    .version = "1.0.0",
    .description = "Trees of glissandi after Xenakis's arborescences: lines slide and branch each cycle, and the tree turns over (inverted, retrograde) from one cycle to the next",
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
