// Sieve: a Phase instrument plugin after Xenakis's sieve theory (Nomos Alpha, Psappha, Pléïades).
//
// A sieve is a set of integers built from residue classes: "every 5th step from step 2" is the class
// (5, 2), and classes combine by union, intersection, symmetric difference and subtraction. One sieve
// over the steps of the song gives the rhythm; another over a ladder of semitones, quarter tones or
// third tones gives the pitches. The rhythm repeats only after the lowest common multiple of the
// moduli, so three small numbers make a long, irregular, yet strictly periodic pattern.
//
// It plays struck sounds (sixxen-like mistuned metal bars, wood, skin, gong), each hit louder the
// more classes it belongs to. Everything follows from the transport position, so the picture (draw)
// shows exactly what plays.
//
// Build: make -C sdk SRC=../plugins PLUGINS=sieve

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VOICES 32
#define MODES 6
#define MAX_PITCHES 128
#define TWO_PI 6.283185307179586

enum {
    P_STEP, P_AM, P_AS, P_OP1, P_BM, P_BS, P_OP2, P_CM, P_CS, P_EVOLVE,
    P_MODE, P_UNIT, P_PM1, P_PS1, P_POP, P_PM2, P_PS2, P_LOW, P_RANGE, P_ORDER,
    P_TIMBRE, P_DECAY, P_TONE, P_DETUNE, P_ACCENT, P_WIDTH, P_LEVEL,
    P_PRESS,
    P_COUNT
};

static const char *const steps[] = { "1/8", "1/16", "1/32", "1/8T", "1/16T" };
static const double stepBeats[] = { 0.5, 0.25, 0.125, 1.0 / 3, 1.0 / 6 };
static const char *const ops[] = { "∪ or", "∩ and", "△ xor", "− minus" };
static const char *const modes[] = { "auto", "sieve", "held", "anchored" };
static const char *const units[] = { "semitone", "quarter tone", "third tone", "whole tone" };
static const double unitSemis[] = { 1, 0.5, 2.0 / 3, 2 };
static const char *const orders[] = { "rise", "fall", "zigzag", "by class", "random" };
static const char *const timbres[] = { "sixxen", "wood", "skin", "gong" };
static const char *const presses[] = { "wait", "strike" };

#define MAIN PHASE_PARAM_MAIN
static const PhaseParam params[P_COUNT] = {
    [P_STEP]   = { "step", "Step", "", 0, 4, 1, 1, MAIN, steps, "The grid the time sieve counts in" },
    [P_AM]     = { "a_mod", "A every", "", 1, 32, 3, 1, MAIN, NULL, "Class A: every nth step…" },
    [P_AS]     = { "a_shift", "A from", "", 0, 31, 0, 1, 0, NULL, "…starting from this step" },
    [P_OP1]    = { "op1", "A · B", "", 0, 3, 0, 1, MAIN, ops, "How A and B combine: either, both, one but not both, A without B" },
    [P_BM]     = { "b_mod", "B every", "", 1, 32, 8, 1, MAIN, NULL, NULL },
    [P_BS]     = { "b_shift", "B from", "", 0, 31, 5, 1, 0, NULL, NULL },
    [P_OP2]    = { "op2", "· C", "", 0, 3, 3, 1, MAIN, ops, "How the result combines with C" },
    [P_CM]     = { "c_mod", "C every", "", 1, 32, 7, 1, MAIN, NULL, NULL },
    [P_CS]     = { "c_shift", "C from", "", 0, 31, 3, 1, 0, NULL, NULL },
    [P_EVOLVE] = { "evolve", "Evolve", "", 0, 8, 0, 1, 0, NULL, "Moves B along one step this many times per 16 bars, so the rhythm slowly shifts" },
    [P_MODE]   = { "mode", "Notes", "", 0, 3, 0, 1, 0, modes, "auto: anchored while notes are held, else the sieve; sieve: always the sieve from Low; held: the held notes; anchored: the sieve built up from the lowest held note" },
    [P_UNIT]   = { "unit", "Unit", "", 0, 3, 0, 1, MAIN, units, "The step of the pitch ladder the pitch sieve picks from" },
    [P_PM1]    = { "p_mod1", "P every", "", 1, 24, 3, 1, 0, NULL, "Pitch class one: every nth rung of the ladder…" },
    [P_PS1]    = { "p_shift1", "P from", "", 0, 23, 0, 1, 0, NULL, NULL },
    [P_POP]    = { "p_op", "P · Q", "", 0, 3, 0, 1, 0, ops, NULL },
    [P_PM2]    = { "p_mod2", "Q every", "", 1, 24, 4, 1, 0, NULL, NULL },
    [P_PS2]    = { "p_shift2", "Q from", "", 0, 23, 1, 1, 0, NULL, NULL },
    [P_LOW]    = { "low", "Low note", "", 24, 96, 48, 1, 0, NULL, "Where the ladder starts (MIDI number) when no note anchors it" },
    [P_RANGE]  = { "range", "Range", "st", 6, 60, 30, 1, MAIN, NULL, "How far the ladder climbs, in semitones" },
    [P_ORDER]  = { "order", "Order", "", 0, 4, 2, 1, MAIN, orders, "Which pitch each hit takes: climbing with time, falling, back and forth, by the class that hit, or at random" },
    [P_TIMBRE] = { "timbre", "Timbre", "", 0, 3, 0, 1, MAIN, timbres, "sixxen: metal bars tuned a little apart (as in Pléïades); wood; skin; gong" },
    [P_DECAY]  = { "decay", "Decay", "s", 0.05f, 8, 1.2f, 0, PHASE_PARAM_LOG | MAIN, NULL, NULL },
    [P_TONE]   = { "tone", "Tone", "", 0, 1, 0.55f, 0, 0, NULL, "Brightness of the upper partials" },
    [P_DETUNE] = { "detune", "Mistune", "", 0, 1, 0.35f, 0, 0, NULL, "Each bar out of tune by its own amount, up to a quarter tone" },
    [P_ACCENT] = { "accent", "Accent", "", 0, 1, 0.6f, 0, 0, NULL, "How much louder hits in several classes play" },
    [P_WIDTH]  = { "width", "Width", "", 0, 1, 0.7f, 0, 0, NULL, "Spreads the classes: A left, B centre, C right" },
    [P_LEVEL]  = { "level", "Level", "dB", -36, 6, -8, 0, 0, NULL, NULL },
    [P_PRESS]  = { "press", "On key", "", 0, 1, 1, 1, MAIN, presses, "strike: a key sounds the moment it's pressed, then the sieve carries on with it; wait: keys only change the notes the sieve plays" },
};

static const char *const groups[P_COUNT] = {
    "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve", "Time sieve",
    "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve", "Pitch sieve",
    "Sound", "Sound", "Sound", "Sound", "Sound", "Sound", "Sound",
    "Pitch sieve",
};

// MARK: Sieves (shared by playing and drawing)

static int iv(const float *v, int p) { return (int)lrintf(v[p]); }
static int clampi(int x, int lo, int hi) { return x < lo ? lo : x > hi ? hi : x; }
static long long modp(long long a, long long m) { return ((a % m) + m) % m; }

static int combine(int op, int a, int b) {
    switch (op) {
    case 1: return a && b;
    case 2: return a != b;
    case 3: return a && !b;
    default: return a || b;
    }
}

typedef struct {
    double step;
    int am, as, bm, bs, cm, cs, op1, op2, evolve;
} Time;

static void timeSieve(const float *v, Time *t) {
    t->step = stepBeats[clampi(iv(v, P_STEP), 0, 4)];
    t->am = clampi(iv(v, P_AM), 1, 32); t->as = iv(v, P_AS);
    t->bm = clampi(iv(v, P_BM), 1, 32); t->bs = iv(v, P_BS);
    t->cm = clampi(iv(v, P_CM), 1, 32); t->cs = iv(v, P_CS);
    t->op1 = clampi(iv(v, P_OP1), 0, 3); t->op2 = clampi(iv(v, P_OP2), 0, 3);
    t->evolve = clampi(iv(v, P_EVOLVE), 0, 8);
}

// Which classes step n is in (bits A, B, C), and whether the sieve lets it through.
static int classes(const Time *t, long long n, int *hit) {
    long long drift = (long long)floor(n * t->step * t->evolve / 64.0);
    int a = modp(n - t->as, t->am) == 0;
    int b = modp(n - t->bs - drift, t->bm) == 0;
    int c = modp(n - t->cs, t->cm) == 0;
    *hit = combine(t->op2, combine(t->op1, a, b), c);
    return a | b << 1 | c << 2;
}

static long long gcdll(long long a, long long b) { while (b) { long long r = a % b; a = b; b = r; } return a; }
static long long period(const Time *t) {
    long long l = t->am;
    l = l / gcdll(l, t->bm) * t->bm;
    return l / gcdll(l, t->cm) * t->cm;
}

// The rungs the pitch sieve keeps, in semitones above the ladder's foot. Returns how many.
static int pitchSieve(const float *v, float *out) {
    double u = unitSemis[clampi(iv(v, P_UNIT), 0, 3)];
    int m1 = clampi(iv(v, P_PM1), 1, 24), s1 = iv(v, P_PS1), m2 = clampi(iv(v, P_PM2), 1, 24), s2 = iv(v, P_PS2);
    int op = clampi(iv(v, P_POP), 0, 3), n = 0;
    int rungs = (int)(v[P_RANGE] / u + 1e-6);
    for (int j = 0; j <= rungs && n < MAX_PITCHES; j++)
        if (combine(op, modp(j - s1, m1) == 0, modp(j - s2, m2) == 0)) out[n++] = (float)(j * u);
    if (n == 0) out[n++] = 0;
    return n;
}

static uint32_t hash(uint32_t x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}
static float uhash(uint32_t a, uint32_t b) { return (float)(hash(a * 0x9E3779B1U ^ hash(b)) >> 8) / 16777216.0f; }

// Which of `count` pitches step n plays.
static int pick(int order, long long n, int cls, int count) {
    if (count <= 1) return 0;
    switch (order) {
    case 0: return (int)modp(n, count);
    case 1: return count - 1 - (int)modp(n, count);
    case 2: { long long p = modp(n, 2 * count - 2); return (int)(p < count ? p : 2 * count - 2 - p); }
    case 3: { // A low, B middle, C high: the lowest class the step is in picks the band
        int band = cls & 1 ? 0 : cls & 2 ? 1 : 2;
        int lo = band * count / 3, hi = (band + 1) * count / 3;
        if (hi <= lo) hi = lo + 1;
        return clampi(lo + (int)(uhash((uint32_t)n, 7) * (hi - lo)), 0, count - 1);
    }
    default: return clampi((int)(uhash((uint32_t)n, 3) * count), 0, count - 1);
    }
}

// MARK: Sound

static const float ratios[4][MODES] = {
    { 1, 2.756f, 5.404f, 8.933f, 0, 0 },          // free bar
    { 1, 3.93f, 9.0f, 0, 0, 0 },                    // wood block
    { 1, 1.594f, 2.136f, 2.296f, 2.653f, 2.918f },   // membrane
    { 1, 1.47f, 2.09f, 2.56f, 3.14f, 3.98f },        // gong
};
static const float amps[4][MODES] = {
    { 1, 0.5f, 0.28f, 0.16f, 0, 0 },
    { 1, 0.35f, 0.15f, 0, 0, 0 },
    { 1, 0.6f, 0.45f, 0.35f, 0.25f, 0.2f },
    { 1, 0.7f, 0.55f, 0.45f, 0.35f, 0.3f },
};
static const float decays[4][MODES] = {
    { 1, 0.45f, 0.25f, 0.15f, 0, 0 },
    { 0.25f, 0.1f, 0.05f, 0, 0, 0 },
    { 0.35f, 0.25f, 0.2f, 0.15f, 0.12f, 0.1f },
    { 1.6f, 1.3f, 1.0f, 0.8f, 0.6f, 0.5f },
};

// Evens out the timbres' loudness.
static const float loudness[4] = { 1, 2, 1.4f, 0.63f };

typedef struct {
    int active, delay, modes;
    double ph[MODES], inc[MODES];
    float env[MODES], mul[MODES], amp[MODES];
    float noise, noiseMul, drop, dropMul, dropDepth;
    float panL, panR;
    uint32_t age;
} Voice;

typedef struct {
    double sr, tempo, beat, expected;
    int playing;
    float v[P_COUNT];
    Voice voices[VOICES];
    int held[128]; float heldVel[128]; int heldCount;
    uint32_t clock, noise;
} Sieve;

static float rnd(Sieve *s) {
    s->noise ^= s->noise << 13; s->noise ^= s->noise >> 17; s->noise ^= s->noise << 5;
    return (float)(s->noise & 0xffffff) / 8388608.0f - 1.0f;
}

static float fallPerSample(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Sieve *s = calloc(1, sizeof(Sieve));
    if (!s) return NULL;
    s->sr = sample_rate;
    s->tempo = 120;
    s->noise = 0x2545F491u;
    for (int i = 0; i < P_COUNT; i++) s->v[i] = params[i].def;
    return s;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) {
    Sieve *s = self;
    for (int i = 0; i < VOICES; i++) s->voices[i].active = 0;
    s->heldCount = 0;
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Sieve *s = self;
    if (index < P_COUNT) s->v[index] = value;
}

static void strike(Sieve *s, float pitch, float vel, float pan, int delay);

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Sieve *s = self;
    if (pitch < 0 || pitch > 127) return;
    int found = 0;
    for (int i = 0; i < s->heldCount; i++) if (s->held[i] == pitch) { s->heldVel[i] = velocity; found = 1; }
    if (!found && s->heldCount < 128) { s->held[s->heldCount] = pitch; s->heldVel[s->heldCount++] = velocity; }
    // A pressed key sounds at once (not at the sieve's next hit), unless the notes come from the sieve alone.
    if (iv(s->v, P_PRESS) == 1 && iv(s->v, P_MODE) != 1) strike(s, (float)pitch, 0.3f + 0.7f * velocity, 0.5f, 0);
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Sieve *s = self;
    for (int i = 0; i < s->heldCount; i++)
        if (s->held[i] == pitch) { s->heldCount--; s->held[i] = s->held[s->heldCount]; s->heldVel[i] = s->heldVel[s->heldCount]; i--; }
}

static void all_notes_off(PhaseInstance *self) { ((Sieve *)self)->heldCount = 0; }

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    Sieve *s = self;
    if (tempo > 1) s->tempo = tempo;
    s->playing = playing;
    if (playing) s->beat = beat;
}

// The pitches hits pick from, low to high, and how loud (the loudest held note). Returns how many.
static int pool(Sieve *s, float *out, float *gain) {
    int mode = clampi(iv(s->v, P_MODE), 0, 3);
    *gain = 1;
    if (s->heldCount == 0 && (mode == 2 || mode == 3)) return 0;
    if (s->heldCount > 0 && mode != 1) {
        float loud = 0; int lowest = 127;
        for (int i = 0; i < s->heldCount; i++) { if (s->heldVel[i] > loud) loud = s->heldVel[i]; if (s->held[i] < lowest) lowest = s->held[i]; }
        *gain = 0.25f + 0.75f * loud;
        if (mode == 2) {
            int n = s->heldCount;
            for (int i = 0; i < n; i++) out[i] = (float)s->held[i];
            for (int i = 1; i < n; i++) for (int j = i; j > 0 && out[j - 1] > out[j]; j--) { float t = out[j]; out[j] = out[j - 1]; out[j - 1] = t; }
            return n;
        }
        int n = pitchSieve(s->v, out);
        for (int i = 0; i < n; i++) out[i] += (float)lowest;
        return n;
    }
    int n = pitchSieve(s->v, out);
    for (int i = 0; i < n; i++) out[i] += s->v[P_LOW];
    return n;
}

static void strike(Sieve *s, float pitch, float vel, float pan, int delay) {
    Voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (!s->voices[i].active) v = &s->voices[i];
    if (!v) { v = &s->voices[0]; for (int i = 1; i < VOICES; i++) if (s->voices[i].age < v->age) v = &s->voices[i]; }
    const int timbre = clampi(iv(s->v, P_TIMBRE), 0, 3);
    const float decay = s->v[P_DECAY], tone = s->v[P_TONE], detune = s->v[P_DETUNE];
    // Each bar (pitch) has its own mistuning, the same every time it's struck.
    uint32_t bar = (uint32_t)lrintf(pitch * 4);
    float cents = detune * 50 * (2 * uhash(bar, 11) - 1);
    double f = 440.0 * pow(2.0, (pitch - 69 + cents / 100) / 12.0);
    v->active = 1;
    v->delay = delay;
    v->age = ++s->clock;
    v->modes = 0;
    vel *= loudness[timbre];
    float bright = 0.25f + 1.5f * tone;
    for (int k = 0; k < MODES; k++) {
        float r = ratios[timbre][k];
        if (r <= 0) break;
        // Upper modes wander a little apart, more so the more mistuned.
        r *= 1 + (k ? 0.012f * detune * (2 * uhash(bar, 20 + k) - 1) : 0);
        double fk = f * r;
        if (fk > s->sr * 0.45) break;
        v->ph[k] = 0;
        v->inc[k] = fk / s->sr;
        v->amp[k] = amps[timbre][k] * powf(bright, (float)k * 0.7f) * vel;
        v->env[k] = 1;
        float d = decay * decays[timbre][k];
        v->mul[k] = fallPerSample(s->sr, d < 0.01f ? 0.01f : d);
        v->modes = k + 1;
    }
    v->noise = timbre == 1 || timbre == 2 ? (0.15f + 0.35f * tone) * vel : 0.05f * vel;
    v->noiseMul = fallPerSample(s->sr, timbre == 2 ? 0.05f : 0.012f);
    v->drop = 1;
    v->dropMul = fallPerSample(s->sr, 0.06f);
    v->dropDepth = timbre == 2 ? 0.35f : 0;
    v->panL = cosf(pan * (float)M_PI_2);
    v->panR = sinf(pan * (float)M_PI_2);
}

static void voices(Sieve *s, float *left, float *right, uint32_t frames) {
    for (int vi = 0; vi < VOICES; vi++) {
        Voice *v = &s->voices[vi];
        if (!v->active) continue;
        for (uint32_t n = 0; n < frames; n++) {
            if (v->delay > 0) { v->delay--; continue; }
            float bend = 1 + v->dropDepth * v->drop;
            float out = v->noise * rnd(s);
            for (int k = 0; k < v->modes; k++) {
                out += sinf((float)(TWO_PI * v->ph[k])) * v->amp[k] * v->env[k];
                v->ph[k] += v->inc[k] * bend; if (v->ph[k] >= 1) v->ph[k] -= 1;
                v->env[k] *= v->mul[k];
            }
            v->noise *= v->noiseMul;
            v->drop *= v->dropMul;
            left[n] += out * v->panL;
            right[n] += out * v->panR;
        }
        float level = v->noise;
        for (int k = 0; k < v->modes; k++) level += v->env[k] * v->amp[k];
        if (v->delay <= 0 && level < 1e-4f) v->active = 0;
    }
}

// Plays the steps in [b0, b1).
static void sequence(Sieve *s, double b0, double b1, double bps, uint32_t frames) {
    Time t; timeSieve(s->v, &t);
    float notes[MAX_PITCHES], gain;
    int count = pool(s, notes, &gain);
    if (count == 0) return;
    const float accent = s->v[P_ACCENT], width = s->v[P_WIDTH];
    const int order = clampi(iv(s->v, P_ORDER), 0, 4);
    for (long long n = (long long)ceil(b0 / t.step - 1e-9); n * t.step < b1 - 1e-12; n++) {
        int hit, cls = classes(&t, n, &hit);
        if (!hit) continue;
        int k = (cls & 1) + (cls >> 1 & 1) + (cls >> 2 & 1);
        float vel = (1.0f - accent * (1.0f - k / 3.0f)) * 0.8f * gain;
        float x = 0; int c = 0;
        if (cls & 1) { x -= 1; c++; }
        if (cls & 2) { c++; }
        if (cls & 4) { x += 1; c++; }
        float pan = 0.5f + 0.5f * width * (c ? x / c : 0);
        int delay = (int)((n * t.step - b0) / bps);
        delay = clampi(delay, 0, (int)frames - 1);
        strike(s, notes[pick(order, n, cls, count)], vel, pan, delay);
    }
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Sieve *s = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const double bps = s->tempo / 60.0 / s->sr;
    const double span = bps * frames;
    int running = s->playing || s->heldCount > 0;
    if (running) {
        double b0 = s->playing ? s->beat : s->expected;
        sequence(s, b0, b0 + span, bps, frames);
        s->expected = b0 + span;
    }
    voices(s, left, right, frames);
    const float gain = powf(10.0f, s->v[P_LEVEL] / 20.0f) * 0.5f;
    for (uint32_t n = 0; n < frames; n++) { left[n] *= gain; right[n] *= gain; }
}

// MARK: Picture

static uint32_t push(PhaseDrawItem *items, uint32_t n, uint32_t max, uint32_t kind, float x, float y, float x2, float y2,
                     float size, float hue, float alpha) {
    if (n >= max) return n;
    items[n] = (PhaseDrawItem){ kind, x, y, x2, y2, size, hue, alpha };
    return n + 1;
}

static void place(double turn, float r, float *x, float *y) {
    double a = M_PI / 2 - TWO_PI * turn;
    *x = r * (float)cos(a);
    *y = r * (float)sin(a);
}

static uint32_t draw(const float *v, double beat, int32_t playing, PhaseDrawItem *items, uint32_t max) {
    (void)playing;
    Time t; timeSieve(v, &t);
    uint32_t n = 0;
    // One turn of the circle: the whole period when it's short enough to show, else 64 steps.
    long long per = period(&t), w = per <= 96 ? per : 64;
    if (w < 8) w = per * (8 / per + (8 % per ? 1 : 0));
    double pos = beat / t.step;
    long long now = (long long)floor(pos);
    long long first = now - modp(now, w);
    const float hues[3] = { 0.58f, 0.13f, 0.93f };
    const float ringR[3] = { 0.50f, 0.62f, 0.74f };
    float dot = 0.9f / (float)w + 0.006f;
    if (dot > 0.035f) dot = 0.035f;
    for (int r = 0; r < 3; r++) n = push(items, n, max, PHASE_DRAW_RING, 0, 0, ringR[r], 0, 0.003f, hues[r], 0.12f);
    n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.9f, 0, 0.003f, -1, 0.15f);
    for (long long j = 0; j < w; j++) {
        long long step = first + j;
        int hit, cls = classes(&t, step, &hit);
        double turn = (double)j / w;
        float x, y;
        for (int r = 0; r < 3; r++) {
            place(turn, ringR[r], &x, &y);
            int in = cls >> r & 1;
            n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, dot * (in ? 0.8f : 0.35f), in ? hues[r] : -1, in ? 0.75f : 0.12f);
        }
        place(turn, 0.9f, &x, &y);
        if (hit) {
            float x0, y0; place(turn, 0.80f, &x0, &y0);
            n = push(items, n, max, PHASE_DRAW_LINE, x0, y0, x, y, 0.004f, -1, 0.35f);
        }
        n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, dot * (hit ? 1.25f : 0.4f), -1, hit ? 0.9f : 0.15f);
        // Just played: a flash that fades over three quarters of a beat.
        double since = (pos - (double)step) * t.step;
        if (hit && since >= 0 && since < 0.75) {
            float life = 1.0f - (float)(since / 0.75);
            n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, dot * (1.3f + 1.2f * life), 0.11f, 0.8f * life * life);
        }
    }
    // The pitch ladder: a ring of rungs inside, the sieve's rungs lit.
    float rungs[MAX_PITCHES];
    int count = pitchSieve(v, rungs);
    double u = unitSemis[clampi(iv(v, P_UNIT), 0, 3)];
    int total = (int)(v[P_RANGE] / u + 1e-6) + 1;
    int playingIndex = -1;
    {
        int hit, cls = classes(&t, now, &hit);
        if (hit && (pos - (double)now) * t.step < 0.75) playingIndex = pick(clampi(iv(v, P_ORDER), 0, 4), now, cls, count);
    }
    for (int j = 0; j < total && j < 256; j++) {
        float x, y; place((double)j / total, 0.32f, &x, &y);
        n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, 0.008f, -1, 0.12f);
    }
    for (int k = 0; k < count; k++) {
        float x, y; place(rungs[k] / u / total, 0.32f, &x, &y);
        int lit = k == playingIndex;
        n = push(items, n, max, PHASE_DRAW_DOT, x, y, 0, 0, lit ? 0.03f : 0.014f, 0.35f + 0.4f * k / count, lit ? 1.0f : 0.6f);
        if (lit) n = push(items, n, max, PHASE_DRAW_LINE, 0, 0, x, y, 0.005f, 0.11f, 0.6f);
    }
    // The playhead.
    float hx, hy; place((pos - first) / w, 0.96f, &hx, &hy);
    float ix, iy; place((pos - first) / w, 0.42f, &ix, &iy);
    n = push(items, n, max, PHASE_DRAW_LINE, ix, iy, hx, hy, 0.006f, -1, 0.55f);
    return n;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.sieve",
    .name = "Sieve",
    .vendor = "Phase",
    .version = "1.0.0",
    .description = "Sequencer after Xenakis's sieves: residue classes combined by union, intersection and difference make the rhythm and the pitches, struck on mistuned metal, wood, skin or gong",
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
