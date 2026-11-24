// Kinetic Gas: a Phase instrument plugin after Xenakis's Pithoprakta (1956), where each string
// player is a molecule of a gas.
//
// Sound events arrive at random as in a Poisson process, so many per beat on average. Each starts at
// a pitch drawn from a bell curve around the centre and, most of the time, slides: its speed is
// drawn from the Maxwell–Boltzmann distribution of molecular speeds, so a higher temperature makes
// faster, wilder glissandi. Durations are exponential. The cloud breathes, thinning and thickening
// over bars. With gravity, events start and land on the notes the track holds, and the gas
// condenses into the chord.
//
// Everything is drawn from hashes of the transport position, so the picture (draw) shows exactly
// what plays, ahead of time too, and a render is the same as playback.
//
// Build: make -C sdk SRC=../plugins PLUGINS=gas

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VOICES 48
#define KS_LEN 4096
#define SLOT 0.125          // beats per Poisson slot
#define MAX_PER_SLOT 16
#define TWO_PI 6.283185307179586

enum {
    P_DENSITY, P_BREATH, P_BREATH_CYCLE, P_SEED,
    P_MODE, P_CENTER, P_SPREAD, P_GRAVITY,
    P_GLISS, P_TEMP, P_DURATION, P_DIRECTION,
    P_TIMBRE, P_DECAY, P_TONE, P_DYNAMICS, P_WIDTH, P_LEVEL,
    P_PRESS,
    P_COUNT
};

static const char *const cycles[] = { "2 bars", "4 bars", "8 bars", "16 bars", "32 bars" };
static const double cycleBeats[] = { 8, 16, 32, 64, 128 };
static const char *const modes[] = { "auto", "free", "held" };
static const char *const timbres[] = { "arco", "pizzicato", "col legno", "flautando" };
static const char *const presses[] = { "wait", "strike" };

#define MAIN PHASE_PARAM_MAIN
static const PhaseParam params[P_COUNT] = {
    [P_DENSITY]   = { "density", "Density", "/beat", 0.25f, 48, 6, 0, PHASE_PARAM_LOG | MAIN, NULL, "Events per beat on average" },
    [P_BREATH]    = { "breath", "Breath", "", 0, 1, 0.5f, 0, MAIN, NULL, "The cloud thins out and thickens again over the breath cycle" },
    [P_BREATH_CYCLE] = { "breath_cycle", "Breath cycle", "", 0, 4, 2, 1, 0, cycles, NULL },
    [P_SEED]      = { "seed", "Seed", "", 0, 99, 0, 1, 0, NULL, "Another cloud with the same statistics" },
    [P_MODE]      = { "mode", "Notes", "", 0, 2, 0, 1, 0, modes, "auto: centred on the held notes while there are any; free: ignores notes; held: plays only while notes are held" },
    [P_CENTER]    = { "center", "Centre", "", 24, 108, 66, 1, MAIN, NULL, "The middle of the cloud (MIDI number) when no notes are held" },
    [P_SPREAD]    = { "spread", "Spread", "st", 0, 36, 10, 0, MAIN, NULL, "How far the cloud reaches either side of the centre (one standard deviation)" },
    [P_GRAVITY]   = { "gravity", "Gravity", "", 0, 1, 0.3f, 0, MAIN, NULL, "Chance an event starts and lands on a held note: 0 is a gas, 1 condenses into the chord" },
    [P_GLISS]     = { "gliss", "Glissandi", "", 0, 1, 0.75f, 0, MAIN, NULL, "Share of events that slide" },
    [P_TEMP]      = { "temperature", "Temperature", "st/beat", 0, 48, 6, 0, MAIN, NULL, "Mean sliding speed (Maxwell–Boltzmann): hotter, faster" },
    [P_DURATION]  = { "duration", "Duration", "beats", 0.05f, 8, 1, 0, PHASE_PARAM_LOG | MAIN, NULL, "Mean length of an event (exponentially distributed)" },
    [P_DIRECTION] = { "direction", "Direction", "", -1, 1, 0, 0, 0, NULL, "Tilts the slides: −1 all down, +1 all up" },
    [P_TIMBRE]    = { "timbre", "Timbre", "", 0, 3, 0, 1, MAIN, timbres, NULL },
    [P_DECAY]     = { "decay", "Decay", "s", 0.05f, 4, 0.7f, 0, PHASE_PARAM_LOG, NULL, "How long pizzicato and col legno ring" },
    [P_TONE]      = { "tone", "Tone", "", 0, 1, 0.5f, 0, 0, NULL, "Brightness" },
    [P_DYNAMICS]  = { "dynamics", "Dynamics", "", 0, 1, 0.6f, 0, 0, NULL, "How much louder some events play than others" },
    [P_WIDTH]     = { "width", "Width", "", 0, 1, 0.8f, 0, 0, NULL, "Scatters the players across the stereo field" },
    [P_LEVEL]     = { "level", "Level", "dB", -36, 6, -10, 0, 0, NULL, NULL },
    [P_PRESS]     = { "press", "On key", "", 0, 1, 1, 1, MAIN, presses, "strike: a key sounds the moment it's pressed (for one event's length), then the cloud gathers round it; wait: keys only pull the cloud" },
};

static const char *const groups[P_COUNT] = {
    "Cloud", "Cloud", "Cloud", "Cloud",
    "Pitch", "Pitch", "Pitch", "Pitch",
    "Motion", "Motion", "Motion", "Motion",
    "Sound", "Sound", "Sound", "Sound", "Sound", "Sound",
    "Pitch",
};

static int iv(const float *v, int p) { return (int)lrintf(v[p]); }
static int clampi(int x, int lo, int hi) { return x < lo ? lo : x > hi ? hi : x; }
static float clampf(float x, float lo, float hi) { return x < lo ? lo : x > hi ? hi : x; }

static uint32_t hash(uint32_t x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}
// Uniform in (0, 1), never 0.
static float uh(uint32_t a, uint32_t b, uint32_t c) {
    return ((float)(hash(a * 0x9E3779B1U ^ hash(b * 0x85EBCA77U ^ hash(c))) >> 8) + 0.5f) / 16777216.0f;
}
static float gauss(float u1, float u2) { return sqrtf(-2 * logf(u1)) * cosf((float)TWO_PI * u2); }

// MARK: The cloud (shared by playing and drawing)

typedef struct {
    double onset, length;  // beats
    float p0, p1, vel, pan;
} Event;

typedef struct {
    int heldCount; int held[128];
    float center;
} Pull;

static float breathAt(const float *v, double beat) {
    double c = cycleBeats[clampi(iv(v, P_BREATH_CYCLE), 0, 4)];
    float swell = 0.5f - 0.5f * (float)cos(TWO_PI * beat / c);
    return 1 - v[P_BREATH] + v[P_BREATH] * swell;
}

static float nearestHeld(const Pull *pull, float p) {
    float best = p, gap = 1e9f;
    for (int i = 0; i < pull->heldCount; i++)
        for (int o = -4; o <= 4; o++) {
            float q = (float)(pull->held[i] + 12 * o);
            if (q < 12 || q > 120) continue;
            if (fabsf(q - p) < gap) { gap = fabsf(q - p); best = q; }
        }
    return best;
}

// The events that start in slot s. Returns how many.
static int slotEvents(const float *v, const Pull *pull, int64_t s, Event *out) {
    const uint32_t seed = (uint32_t)clampi(iv(v, P_SEED), 0, 99) * 7777u + 1;
    const uint32_t slot = (uint32_t)(s & 0xffffffff);
    const float lambda = v[P_DENSITY] * breathAt(v, (double)s * SLOT) * (float)SLOT;
    // Poisson count by inversion.
    float u = uh(seed, slot, 9999), p = expf(-lambda), cdf = p;
    int k = 0;
    while (u > cdf && k < MAX_PER_SLOT) { k++; p *= lambda / k; cdf += p; }
    const float spread = v[P_SPREAD], temp = v[P_TEMP], mean = v[P_DURATION];
    const float lo = 21, hi = 112;
    for (int j = 0; j < k; j++) {
        uint32_t c = (uint32_t)j * 16;
        Event *e = &out[j];
        e->onset = ((double)s + uh(seed, slot, c)) * SLOT;
        float len = -mean * logf(uh(seed, slot, c + 1));
        e->length = clampf(len, 0.03f, mean * 4 + 0.05f);
        float p0 = pull->center + spread * gauss(uh(seed, slot, c + 2), uh(seed, slot, c + 3));
        // Bounce off the ends of the range.
        for (int i = 0; i < 4 && (p0 < lo || p0 > hi); i++) p0 = p0 < lo ? 2 * lo - p0 : 2 * hi - p0;
        p0 = clampf(p0, lo, hi);
        float p1 = p0;
        if (uh(seed, slot, c + 4) < v[P_GLISS]) {
            // Maxwell–Boltzmann: the length of a vector of three normal components (mean ≈ 1.6).
            float a = gauss(uh(seed, slot, c + 5), uh(seed, slot, c + 6));
            float b = gauss(uh(seed, slot, c + 7), uh(seed, slot, c + 8));
            float d = gauss(uh(seed, slot, c + 9), uh(seed, slot, c + 10));
            float speed = temp * sqrtf(a * a + b * b + d * d) / 1.6f;
            float up = uh(seed, slot, c + 11) < 0.5f + 0.5f * v[P_DIRECTION] ? 1.0f : -1.0f;
            p1 = clampf(p0 + up * speed * (float)e->length, lo, hi);
        }
        if (pull->heldCount > 0) {
            if (uh(seed, slot, c + 12) < v[P_GRAVITY]) p0 = nearestHeld(pull, p0);
            if (uh(seed, slot, c + 13) < v[P_GRAVITY]) p1 = nearestHeld(pull, p1);
        }
        e->p0 = p0; e->p1 = p1;
        e->vel = 1 - v[P_DYNAMICS] * uh(seed, slot, c + 14);
        e->pan = 0.5f + 0.5f * v[P_WIDTH] * (2 * uh(seed, slot, c + 15) - 1);
    }
    return k;
}

// MARK: Sound

typedef struct {
    int active, timbre;
    int delay;              // samples until it starts
    double sample, length;  // samples since the start; samples it slides for
    float p0, p1;
    double ph;
    float env, attackStep, releaseMul, decayMul, vel, panL, panR;
    int released;
    float *ks; int ksPos; float ksLp, ksGain;
    float noise, lp;
    uint32_t age;
} Voice;

typedef struct {
    double sr, tempo, beat, expected;
    int playing;
    float v[P_COUNT];
    Voice voices[VOICES];
    float *ksMemory;
    int held[128]; float heldVel[128]; int heldCount;
    uint32_t clock, noise;
} Gas;

static float rnd(Gas *g) {
    g->noise ^= g->noise << 13; g->noise ^= g->noise >> 17; g->noise ^= g->noise << 5;
    return (float)(g->noise & 0xffffff) / 8388608.0f - 1.0f;
}

static float fallPerSample(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Gas *g = calloc(1, sizeof(Gas));
    if (!g) return NULL;
    g->sr = sample_rate;
    g->tempo = 120;
    g->noise = 0x6C8E9CF5u;
    g->ksMemory = calloc((size_t)VOICES * KS_LEN, sizeof(float));
    if (!g->ksMemory) { free(g); return NULL; }
    for (int i = 0; i < VOICES; i++) g->voices[i].ks = g->ksMemory + (size_t)i * KS_LEN;
    for (int i = 0; i < P_COUNT; i++) g->v[i] = params[i].def;
    return g;
}

static void destroy(PhaseInstance *self) {
    Gas *g = self;
    free(g->ksMemory); free(g);
}

static void reset(PhaseInstance *self) {
    Gas *g = self;
    for (int i = 0; i < VOICES; i++) g->voices[i].active = 0;
    g->heldCount = 0;
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Gas *g = self;
    if (index < P_COUNT) g->v[index] = value;
}

static void start(Gas *g, const Event *e, float gain, int delay, double samplesPerBeat);

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Gas *g = self;
    if (pitch < 0 || pitch > 127) return;
    int found = 0;
    for (int i = 0; i < g->heldCount; i++) if (g->held[i] == pitch) { g->heldVel[i] = velocity; found = 1; }
    if (!found && g->heldCount < 128) { g->held[g->heldCount] = pitch; g->heldVel[g->heldCount++] = velocity; }
    // A pressed key sounds at once, unless the cloud ignores notes (free).
    if (iv(g->v, P_PRESS) == 1 && clampi(iv(g->v, P_MODE), 0, 2) != 1) {
        Event e = { 0, g->v[P_DURATION], (float)pitch, (float)pitch, 1, 0.5f };
        start(g, &e, 0.25f + 0.75f * velocity, 0, g->sr * 60.0 / g->tempo);
    }
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Gas *g = self;
    for (int i = 0; i < g->heldCount; i++)
        if (g->held[i] == pitch) { g->heldCount--; g->held[i] = g->held[g->heldCount]; g->heldVel[i] = g->heldVel[g->heldCount]; i--; }
}

static void all_notes_off(PhaseInstance *self) { ((Gas *)self)->heldCount = 0; }

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    Gas *g = self;
    if (tempo > 1) g->tempo = tempo;
    g->playing = playing;
    if (playing) g->beat = beat;
}

static float hz(float pitch) { return 440.0f * powf(2.0f, (pitch - 69) / 12.0f); }

// Evens out the timbres' loudness.
static const float loudness[4] = { 1, 0.45f, 2.5f, 0.75f };

static void start(Gas *g, const Event *e, float gain, int delay, double samplesPerBeat) {
    Voice *v = NULL;
    for (int i = 0; i < VOICES && !v; i++) if (!g->voices[i].active) v = &g->voices[i];
    if (!v) { v = &g->voices[0]; for (int i = 1; i < VOICES; i++) if (g->voices[i].age < v->age) v = &g->voices[i]; }
    const int timbre = clampi(iv(g->v, P_TIMBRE), 0, 3);
    const float tone = g->v[P_TONE];
    v->active = 1;
    v->timbre = timbre;
    v->delay = delay;
    v->sample = 0;
    v->length = e->length * samplesPerBeat;
    v->p0 = e->p0; v->p1 = e->p1;
    v->ph = 0;
    v->vel = e->vel * gain * loudness[timbre];
    v->released = 0;
    v->age = ++g->clock;
    v->panL = cosf(e->pan * (float)M_PI_2);
    v->panR = sinf(e->pan * (float)M_PI_2);
    v->lp = 0;
    switch (timbre) {
    case 0: // arco: a bowed attack, held for the length
        v->env = 0;
        v->attackStep = 1.0f / (float)(0.07 * g->sr);
        v->releaseMul = fallPerSample(g->sr, 0.25f);
        v->noise = 0.08f + 0.1f * tone;
        break;
    case 1: { // pizzicato: a plucked string
        float d = (float)(g->sr / hz(e->p0));
        int len = clampi((int)d + 2, 4, KS_LEN - 2);
        for (int i = 0; i < KS_LEN; i++) v->ks[i] = 0;
        float lp = 0;
        for (int i = 0; i < len; i++) { lp += (0.3f + 0.6f * tone) * (rnd(g) - lp); v->ks[i] = lp; }
        v->ksPos = len;
        v->ksLp = 0;
        v->ksGain = fallPerSample(g->sr, g->v[P_DECAY]);
        v->env = 1;
        break;
    }
    case 2: // col legno: the wood of the bow, a tick with a short pitch
        v->env = 1;
        v->decayMul = fallPerSample(g->sr, 0.04f + 0.25f * g->v[P_DECAY]);
        v->noise = 0.6f;
        break;
    default: // flautando: airy, nearly pure
        v->env = 0;
        v->attackStep = 1.0f / (float)(0.12 * g->sr);
        v->releaseMul = fallPerSample(g->sr, 0.4f);
        v->noise = 0.05f + 0.06f * tone;
        break;
    }
}

static void voices(Gas *g, float *left, float *right, uint32_t frames) {
    const float tone = g->v[P_TONE];
    const int harmonics = 3 + (int)(tone * 9);
    const float lpA = 0.05f + 0.6f * tone;
    for (int vi = 0; vi < VOICES; vi++) {
        Voice *v = &g->voices[vi];
        if (!v->active) continue;
        for (uint32_t n = 0; n < frames; n++) {
            if (v->delay > 0) { v->delay--; continue; }
            float x = v->length > 0 ? (float)(v->sample / v->length) : 1;
            if (x > 1) x = 1;
            float f = hz(v->p0 + (v->p1 - v->p0) * x);
            double inc = f / g->sr;
            float s;
            switch (v->timbre) {
            case 0: { // a band-limited saw from the sine and its harmonics, by recurrence
                float th = (float)(TWO_PI * v->ph), s1 = sinf(th), c2 = 2 * cosf(th), prev = 0, cur = s1;
                s = 0;
                for (int k = 1; k <= harmonics && f * k < g->sr * 0.45; k++) {
                    s += cur / k;
                    float next = c2 * cur - prev; prev = cur; cur = next;
                }
                s = 0.55f * s + v->noise * rnd(g);
                v->lp += lpA * (s - v->lp);
                s = v->lp;
                break;
            }
            case 1: {
                double d = g->sr / f - 0.5;
                if (d > KS_LEN - 2) d = KS_LEN - 2;
                if (d < 2) d = 2;
                double rp = v->ksPos - d;
                while (rp < 0) rp += KS_LEN;
                int i0 = (int)rp; float fr = (float)(rp - i0);
                float y = v->ks[i0] + (v->ks[(i0 + 1) % KS_LEN] - v->ks[i0]) * fr;
                float avg = 0.5f * (y + v->ksLp);
                v->ksLp = y;
                v->ks[v->ksPos] = (avg + 0.5f * tone * (y - avg)) * v->ksGain;
                v->ksPos = (v->ksPos + 1) % KS_LEN;
                s = y * 3.5f;
                break;
            }
            case 2: {
                float th = (float)(TWO_PI * v->ph);
                s = sinf(th) + 0.4f * sinf(2 * th) + 0.25f * sinf(3.01f * th) + v->noise * rnd(g);
                v->noise *= 0.996f;
                v->env *= v->decayMul;
                break;
            }
            default: {
                float th = (float)(TWO_PI * v->ph);
                s = sinf(th) + 0.12f * sinf(2 * th);
                float air = v->noise * rnd(g);
                v->lp += 0.2f * (air - v->lp);
                s += v->lp * 2;
                break;
            }
            }
            v->ph += inc; if (v->ph >= 1) v->ph -= 1;
            if (v->timbre == 0 || v->timbre == 3) {
                if (!v->released && v->sample >= v->length) v->released = 1;
                if (v->released) v->env *= v->releaseMul;
                else if (v->env < 1) { v->env += v->attackStep; if (v->env > 1) v->env = 1; }
            }
            v->sample += 1;
            float a = s * v->env * v->vel;
            left[n] += a * v->panL;
            right[n] += a * v->panR;
        }
        float level = v->timbre == 1 ? fabsf(v->ks[(v->ksPos + KS_LEN - 1) % KS_LEN]) + fabsf(v->ksLp) : v->env;
        int sustaining = (v->timbre == 0 || v->timbre == 3) && !v->released;
        if (v->delay <= 0 && !sustaining && level < 1e-4f) v->active = 0;
        if (fabsf(v->lp) < 1e-15f) v->lp = 0;
    }
}

static void pull(Gas *g, Pull *p, float *gain) {
    const int mode = clampi(iv(g->v, P_MODE), 0, 2);
    p->heldCount = 0;
    p->center = g->v[P_CENTER];
    *gain = 1;
    if (mode == 1 || g->heldCount == 0) return;
    float sum = 0, loud = 0;
    for (int i = 0; i < g->heldCount; i++) {
        p->held[p->heldCount++] = g->held[i];
        sum += (float)g->held[i];
        if (g->heldVel[i] > loud) loud = g->heldVel[i];
    }
    p->center = sum / g->heldCount;
    *gain = 0.25f + 0.75f * loud;
}

static void sequence(Gas *g, double b0, double b1, double bps, uint32_t frames) {
    Pull p; float gain;
    pull(g, &p, &gain);
    if (clampi(iv(g->v, P_MODE), 0, 2) == 2 && g->heldCount == 0) return;
    Event events[MAX_PER_SLOT];
    for (int64_t s = (int64_t)floor(b0 / SLOT); (double)s * SLOT < b1; s++) {
        int k = slotEvents(g->v, &p, s, events);
        for (int j = 0; j < k; j++) {
            if (events[j].onset < b0 || events[j].onset >= b1) continue;
            int delay = clampi((int)((events[j].onset - b0) / bps), 0, (int)frames - 1);
            start(g, &events[j], gain, delay, 1.0 / bps);
        }
    }
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Gas *g = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const double bps = g->tempo / 60.0 / g->sr;
    const double span = bps * frames;
    int running = g->playing || g->heldCount > 0;
    if (running) {
        double b0 = g->playing ? g->beat : g->expected;
        sequence(g, b0, b0 + span, bps, frames);
        g->expected = b0 + span;
    }
    voices(g, left, right, frames);
    const float gain = powf(10.0f, g->v[P_LEVEL] / 20.0f) * 0.4f;
    for (uint32_t n = 0; n < frames; n++) { left[n] *= gain; right[n] *= gain; }
}

// MARK: Picture

static uint32_t push(PhaseDrawItem *items, uint32_t n, uint32_t max, uint32_t kind, float x, float y, float x2, float y2,
                     float size, float hue, float alpha) {
    if (n >= max) return n;
    items[n] = (PhaseDrawItem){ kind, x, y, x2, y2, size, hue, alpha };
    return n + 1;
}

// Time runs left to right, now at x = 0.55; pitch runs up.
static uint32_t draw(const float *v, double beat, int32_t playing, PhaseDrawItem *items, uint32_t max) {
    (void)playing;
    const double past = 6, ahead = 2;
    const float nowX = 0.55f;
    Pull p = { .heldCount = 0, .center = v[P_CENTER] };
    const float half = fmaxf(v[P_SPREAD] * 2.4f, 7);
    #define X(t) (nowX + (float)(((t) - beat) * ((1 + nowX) / past)))
    #define Y(q) clampf(((q) - p.center) / half * 0.9f, -0.98f, 0.98f)
    uint32_t n = 0;
    // Octave lines around the centre, and now.
    for (int o = -4; o <= 4; o++) {
        float y = Y(p.center + 12 * o);
        if (fabsf(y) < 0.97f) n = push(items, n, max, PHASE_DRAW_LINE, -1, y, 1, y, 0.002f, -1, o == 0 ? 0.14f : 0.06f);
    }
    n = push(items, n, max, PHASE_DRAW_LINE, nowX, -1, nowX, 1, 0.004f, -1, 0.35f);
    Event events[MAX_PER_SLOT];
    const int pizz = clampi(iv(v, P_TIMBRE), 0, 3) == 1 || clampi(iv(v, P_TIMBRE), 0, 3) == 2;
    // Events that may still show: any that start within the window, plus long ones from before.
    const double longest = v[P_DURATION] * 4 + 0.05;
    for (int64_t s = (int64_t)floor((beat - past - longest) / SLOT); (double)s * SLOT < beat + ahead; s++) {
        int k = slotEvents(v, &p, s, events);
        for (int j = 0; j < k; j++) {
            const Event *e = &events[j];
            double end = e->onset + e->length;
            if (end < beat - past) continue;
            float slope = e->p1 - e->p0;
            float hue = slope > 0.5f ? 0.05f : slope < -0.5f ? 0.55f : 0.14f;
            int sounding = e->onset <= beat && beat < end;
            int future = e->onset > beat;
            float age = (float)((beat - end) / past);
            float alpha = future ? 0.18f : sounding ? 0.95f : 0.55f * (1 - age);
            if (alpha <= 0.01f) continue;
            // The part inside the window.
            double t0 = fmax(e->onset, beat - past), t1 = fmin(end, beat + ahead);
            float q0 = e->p0 + (e->p1 - e->p0) * (float)((t0 - e->onset) / e->length);
            float q1 = e->p0 + (e->p1 - e->p0) * (float)((t1 - e->onset) / e->length);
            n = push(items, n, max, PHASE_DRAW_LINE, X(t0), Y(q0), X(t1), Y(q1), sounding ? 0.009f : 0.005f, hue, alpha * (pizz ? 0.5f : 1));
            if ((pizz || sounding) && e->onset >= beat - past)
                n = push(items, n, max, PHASE_DRAW_DOT, X(e->onset), Y(e->p0), 0, 0, 0.011f * (0.5f + e->vel), hue, alpha);
            if (sounding) {
                // The molecule, where it is now.
                float x = (float)((beat - e->onset) / e->length), q = e->p0 + (e->p1 - e->p0) * x;
                n = push(items, n, max, PHASE_DRAW_DOT, nowX, Y(q), 0, 0, 0.022f * (0.5f + e->vel), 0.11f, 0.9f);
            }
        }
    }
    #undef X
    #undef Y
    return n;
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.gas",
    .name = "Kinetic Gas",
    .vendor = "Phase",
    .version = "1.0.0",
    .description = "A cloud of glissandi after Pithoprakta: Poisson arrivals, pitches on a bell curve, sliding speeds from the Maxwell–Boltzmann distribution",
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
