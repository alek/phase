// Gendy: a Phase instrument plugin after Xenakis's dynamic stochastic synthesis (GENDYN, used for
// Gendy3 and S.709).
//
// The waveform is a polygon of breakpoints. Each time the wave passes a breakpoint, its height and
// the time to the next one take a random step (from a Cauchy, logistic, arcsine… distribution) and
// bounce off mirrors so they stay in range. Small steps keep the wave near its starting sine: a
// tone that shimmers. Large steps tear it into noise; letting the durations wander makes the pitch
// slide and crack. The note you play sets the period the durations walk around.
//
// Build: make -C sdk SRC=../plugins PLUGINS=gendy

#include "phase_plugin.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define VOICES 36
#define MAX_POINTS 64
#define TWO_PI 6.283185307179586

enum {
    P_POINTS, P_DIST, P_ASTEP, P_DSTEP, P_FREEDOM, P_INERTIA, P_CURVE,
    P_BREATH, P_BREATH_CYCLE, P_VELCHAOS,
    P_UNISON, P_SPREAD, P_TONE, P_ATTACK, P_RELEASE, P_LEVEL,
    P_COUNT
};

static const char *const dists[] = { "cauchy", "logistic", "hyperbolic cos", "arcsine", "exponential", "uniform" };
static const char *const curves[] = { "lines", "smooth" };
static const char *const cycles[] = { "1 bar", "2 bars", "4 bars", "8 bars", "16 bars", "32 bars" };
static const double cycleBeats[] = { 4, 8, 16, 32, 64, 128 };

#define MAIN PHASE_PARAM_MAIN
static const PhaseParam params[P_COUNT] = {
    [P_POINTS]   = { "points", "Points", "", 3, MAX_POINTS, 12, 1, MAIN, NULL, "Breakpoints in one period of the wave" },
    [P_DIST]     = { "dist", "Distribution", "", 0, 5, 0, 1, MAIN, dists, "The shape of the random steps: Cauchy and hyperbolic cosine leap now and then, arcsine swings to the edges, uniform is even" },
    [P_ASTEP]    = { "amp_step", "Amp walk", "", 0, 1, 0.08f, 0, MAIN, NULL, "How far each breakpoint's height steps per period: tone into noise" },
    [P_DSTEP]    = { "dur_step", "Time walk", "", 0, 1, 0.06f, 0, MAIN, NULL, "How far each breakpoint's spacing steps per period" },
    [P_FREEDOM]  = { "freedom", "Pitch freedom", "", 0, 1, 0.04f, 0, MAIN, NULL, "How far the spacings may stray from the played pitch: 0 holds it exactly, higher lets it slide and crack" },
    [P_INERTIA]  = { "inertia", "Inertia", "", 0, 1, 0.3f, 0, 0, NULL, "Second-order walk: steps keep going the way they went, for slower, sweeping changes" },
    [P_CURVE]    = { "curve", "Between points", "", 0, 1, 0, 1, 0, curves, "Straight lines (the original, buzzy) or smooth curves" },
    [P_BREATH]   = { "breath", "Breath", "", 0, 1, 0.3f, 0, MAIN, NULL, "Swells the walks up and down with the song" },
    [P_BREATH_CYCLE] = { "breath_cycle", "Breath cycle", "", 0, 5, 2, 1, 0, cycles, NULL },
    [P_VELCHAOS] = { "vel_chaos", "Velocity → chaos", "", 0, 1, 0.5f, 0, 0, NULL, "Harder notes walk further" },
    [P_UNISON]   = { "unison", "Unison", "", 1, 3, 2, 1, 0, NULL, "Independent walkers per note" },
    [P_SPREAD]   = { "spread", "Spread", "", 0, 1, 0.7f, 0, 0, NULL, "Pans the unison walkers apart" },
    [P_TONE]     = { "tone", "Tone", "Hz", 200, 18000, 7000, 0, PHASE_PARAM_LOG | MAIN, NULL, "Lowpass" },
    [P_ATTACK]   = { "attack", "Attack", "s", 0.002f, 8, 0.4f, 0, PHASE_PARAM_LOG | MAIN, NULL, NULL },
    [P_RELEASE]  = { "release", "Release", "s", 0.01f, 12, 1.5f, 0, PHASE_PARAM_LOG | MAIN, NULL, NULL },
    [P_LEVEL]    = { "level", "Level", "dB", -36, 6, -12, 0, 0, NULL, NULL },
};

static const char *const groups[P_COUNT] = {
    "Walk", "Walk", "Walk", "Walk", "Walk", "Walk", "Walk",
    "Motion", "Motion", "Motion",
    "Sound", "Sound", "Sound", "Sound", "Sound", "Sound",
};

static int iv(const float *v, int p) { return (int)lrintf(v[p]); }
static int clampi(int x, int lo, int hi) { return x < lo ? lo : x > hi ? hi : x; }

static uint32_t hash(uint32_t x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}
static float uhash(uint32_t a, uint32_t b) { return (float)(hash(a * 0x9E3779B1U ^ hash(b)) >> 8) / 16777216.0f; }

// A step from distribution `d`, for u in (0, 1): roughly -1..1, with the tails each distribution has.
static float distribute(int d, float u) {
    if (u < 1e-6f) u = 1e-6f;
    if (u > 1 - 1e-6f) u = 1 - 1e-6f;
    float x;
    switch (d) {
    case 0: x = 0.25f * tanf((float)M_PI * (u - 0.5f) * 0.97f); break;
    case 1: x = 0.3f * logf(u / (1 - u)); break;
    case 2: x = 0.45f * logf(tanf((float)M_PI_2 * u)); break;
    case 3: x = -cosf((float)M_PI * u); break;
    case 4: x = (u < 0.5f ? -1.0f : 1.0f) * -0.35f * logf(u < 0.5f ? 2 * u : 2 * (1 - u)); break;
    default: x = 2 * u - 1; break;
    }
    return x < -3 ? -3 : x > 3 ? 3 : x;
}

// Folds x back into [lo, hi] as if between two mirrors.
static float mirror(float x, float lo, float hi) {
    float span = hi - lo;
    if (span <= 0) return lo;
    for (int i = 0; i < 8 && (x < lo || x > hi); i++) x = x < lo ? 2 * lo - x : 2 * hi - x;
    return x < lo ? lo : x > hi ? hi : x;
}

// MARK: Sound

typedef struct {
    int active, releasing, pitch, n, seg;
    float amp[MAX_POINTS], ampV[MAX_POINTS];
    float dur[MAX_POINTS], durV[MAX_POINTS];   // in units of the nominal spacing
    double t;                                   // samples into the current segment
    double nominal;                             // samples per segment at the played pitch
    float vel, env, attackStep, releaseMul;
    float lp1, lp2, dcIn, dcOut;
    float panL, panR;
    uint32_t rng, age;
} Walker;

typedef struct {
    double sr, beat;
    float v[P_COUNT];
    Walker w[VOICES];
    uint32_t clock;
} Gendy;

static float urand(Walker *w) {
    w->rng ^= w->rng << 13; w->rng ^= w->rng >> 17; w->rng ^= w->rng << 5;
    return (float)(w->rng >> 8) / 16777216.0f;
}

static float fallPerSample(double sr, float seconds) { return expf(logf(0.001f) / (float)(seconds * sr)); }

static PhaseInstance *create(double sample_rate, uint32_t max_frames) {
    (void)max_frames;
    Gendy *g = calloc(1, sizeof(Gendy));
    if (!g) return NULL;
    g->sr = sample_rate;
    for (int i = 0; i < P_COUNT; i++) g->v[i] = params[i].def;
    return g;
}

static void destroy(PhaseInstance *self) { free(self); }

static void reset(PhaseInstance *self) {
    Gendy *g = self;
    for (int i = 0; i < VOICES; i++) g->w[i].active = 0;
}

static void set_param(PhaseInstance *self, uint32_t index, float value) {
    Gendy *g = self;
    if (index < P_COUNT) g->v[index] = value;
}

static void note_on(PhaseInstance *self, int32_t pitch, float velocity) {
    Gendy *g = self;
    if (pitch < 0 || pitch > 127) return;
    const int unison = clampi(iv(g->v, P_UNISON), 1, 3), points = clampi(iv(g->v, P_POINTS), 3, MAX_POINTS);
    const double f = 440.0 * pow(2.0, (pitch - 69) / 12.0);
    for (int u = 0; u < unison; u++) {
        Walker *w = NULL;
        for (int i = 0; i < VOICES && !w; i++) if (!g->w[i].active) w = &g->w[i];
        if (!w) { w = &g->w[0]; for (int i = 1; i < VOICES; i++) if (g->w[i].age < w->age) w = &g->w[i]; }
        memset(w, 0, sizeof(Walker));
        w->active = 1;
        w->pitch = pitch;
        w->n = points;
        w->age = ++g->clock;
        // Seeded by the note and how many came before it, so a render is the same every time.
        w->rng = hash((uint32_t)pitch * 7919u + g->clock * 104729u + (uint32_t)u) | 1;
        w->nominal = g->sr / f / points;
        if (w->nominal < 1) w->nominal = 1;
        for (int k = 0; k < points; k++) {
            w->amp[k] = sinf((float)(TWO_PI * k / points)) * 0.9f;
            w->dur[k] = 1;
        }
        w->vel = 0.3f + 0.7f * velocity;
        w->attackStep = 1.0f / (float)(g->v[P_ATTACK] * g->sr);
        float pan = unison == 1 ? 0.5f : 0.5f + 0.5f * g->v[P_SPREAD] * (2.0f * u / (unison - 1) - 1);
        w->panL = cosf(pan * (float)M_PI_2);
        w->panR = sinf(pan * (float)M_PI_2);
    }
}

static void note_off(PhaseInstance *self, int32_t pitch) {
    Gendy *g = self;
    for (int i = 0; i < VOICES; i++)
        if (g->w[i].active && !g->w[i].releasing && g->w[i].pitch == pitch) {
            g->w[i].releasing = 1;
            g->w[i].releaseMul = fallPerSample(g->sr, g->v[P_RELEASE]);
        }
}

static void all_notes_off(PhaseInstance *self) {
    Gendy *g = self;
    for (int i = 0; i < VOICES; i++) if (g->w[i].active) note_off(self, g->w[i].pitch);
}

static void set_transport(PhaseInstance *self, double tempo, double beat, int32_t playing) {
    (void)tempo; (void)playing;
    ((Gendy *)self)->beat = beat;
}

// How strongly the walks move right now: 1 at the top of a breath.
static float breathAt(const float *v, double beat) {
    double c = cycleBeats[clampi(iv(v, P_BREATH_CYCLE), 0, 5)];
    float swell = 0.5f - 0.5f * (float)cos(TWO_PI * beat / c);
    return 1 - v[P_BREATH] + v[P_BREATH] * swell * 1.6f;
}

// Moves breakpoint k on: its height and the time to the next one take a step.
static void walk(Gendy *g, Walker *w, int k, float ampStep, float durStep, float freedom, float inertia, int dist) {
    float a = distribute(dist, urand(w)) * ampStep;
    float d = distribute(dist, urand(w)) * durStep;
    if (inertia > 0) {
        w->ampV[k] = mirror(w->ampV[k] * inertia + a, -ampStep * 2, ampStep * 2);
        w->durV[k] = mirror(w->durV[k] * inertia + d, -durStep * 2, durStep * 2);
        a = w->ampV[k]; d = w->durV[k];
    }
    w->amp[k] = mirror(w->amp[k] + a, -1, 1);
    w->dur[k] = mirror(w->dur[k] + d, 1 - freedom * 0.9f, 1 + freedom * 3);
    (void)g;
}

static void process(PhaseInstance *self, float *left, float *right, uint32_t frames) {
    Gendy *g = self;
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    const int dist = clampi(iv(g->v, P_DIST), 0, 5), smooth = iv(g->v, P_CURVE) == 1;
    const float breath = breathAt(g->v, g->beat);
    const float inertia = g->v[P_INERTIA] * 0.9f, freedom = g->v[P_FREEDOM], velChaos = g->v[P_VELCHAOS];
    // One-pole lowpass, twice.
    float fc = g->v[P_TONE];
    if (fc > g->sr * 0.45) fc = (float)(g->sr * 0.45);
    const float lpA = 1 - expf((float)(-TWO_PI * fc / g->sr));
    const float level = powf(10.0f, g->v[P_LEVEL] / 20.0f);
    for (int vi = 0; vi < VOICES; vi++) {
        Walker *w = &g->w[vi];
        if (!w->active) continue;
        float chaos = breath * (1 - velChaos + velChaos * w->vel * 1.4f);
        float ampStep = g->v[P_ASTEP] * g->v[P_ASTEP] * 0.6f * chaos;
        float durStep = g->v[P_DSTEP] * g->v[P_DSTEP] * 0.5f * chaos;
        for (uint32_t i = 0; i < frames; i++) {
            int k = w->seg, next = (k + 1) % w->n;
            double len = w->dur[k] * w->nominal;
            if (len < 1) len = 1;
            float x = (float)(w->t / len);
            if (smooth) x = 0.5f - 0.5f * cosf((float)M_PI * x);
            float s = w->amp[k] + (w->amp[next] - w->amp[k]) * x;
            w->t += 1;
            if (w->t >= len) {
                w->t -= len;
                w->seg = next;
                walk(g, w, next, ampStep, durStep, freedom, inertia, dist);
            }
            // DC blocker, then the lowpass.
            float dc = s - w->dcIn + 0.995f * w->dcOut;
            w->dcIn = s; w->dcOut = dc;
            w->lp1 += lpA * (dc - w->lp1);
            w->lp2 += lpA * (w->lp1 - w->lp2);
            if (w->releasing) w->env *= w->releaseMul;
            else if (w->env < 1) { w->env += w->attackStep; if (w->env > 1) w->env = 1; }
            float out = w->lp2 * w->env * w->vel * level * 0.35f;
            left[i] += out * w->panL;
            right[i] += out * w->panR;
        }
        if (fabsf(w->lp2) < 1e-15f) w->lp2 = 0;
        if (fabsf(w->lp1) < 1e-15f) w->lp1 = 0;
        if (w->releasing && w->env < 1e-4f) w->active = 0;
    }
}

// MARK: Picture

static uint32_t push(PhaseDrawItem *items, uint32_t n, uint32_t max, uint32_t kind, float x, float y, float x2, float y2,
                     float size, float hue, float alpha) {
    if (n >= max) return n;
    items[n] = (PhaseDrawItem){ kind, x, y, x2, y2, size, hue, alpha };
    return n + 1;
}

// Smooth noise in -1..1 for breakpoint k at time t.
static float noise(uint32_t k, uint32_t salt, double t) {
    double f = floor(t);
    float x = (float)(t - f), a = uhash(k * 31 + salt, (uint32_t)(int64_t)f), b = uhash(k * 31 + salt, (uint32_t)(int64_t)f + 1);
    x = x * x * (3 - 2 * x);
    return 2 * (a + (b - a) * x) - 1;
}

// The wave as it might stand at time t: a polygon around a circle, its radius the height of each
// breakpoint and the angle between two the time between them.
static uint32_t wave(const float *v, double t, float alpha, float scale, int dots, PhaseDrawItem *items, uint32_t n, uint32_t max) {
    const int points = clampi(iv(v, P_POINTS), 3, MAX_POINTS);
    const float b = breathAt(v, t / 4);
    const float as = v[P_ASTEP] * 3.0f * b, ds = v[P_DSTEP] * 2.5f * b + v[P_FREEDOM];
    float r[MAX_POINTS], turn[MAX_POINTS + 1], total = 0;
    for (int k = 0; k < points; k++) {
        float base = sinf((float)(TWO_PI * k / points)) * 0.9f;
        float a = base + as * (noise((uint32_t)k, 1, t) + 0.5f * noise((uint32_t)k, 2, t * 2.3));
        a = mirror(a, -1, 1);
        r[k] = (0.56f + 0.34f * a) * scale;
        float d = 1 + ds * 0.8f * noise((uint32_t)k, 3, t * 0.7);
        turn[k] = total;
        total += d < 0.1f ? 0.1f : d;
    }
    for (int k = 0; k < points; k++) {
        int j = (k + 1) % points;
        double a0 = M_PI / 2 - TWO_PI * turn[k] / total, a1 = M_PI / 2 - TWO_PI * (j ? turn[j] / total : 1);
        float x0 = r[k] * (float)cos(a0), y0 = r[k] * (float)sin(a0), x1 = r[j] * (float)cos(a1), y1 = r[j] * (float)sin(a1);
        float hue = (float)fmod(0.55 + 0.35 * (r[k] / scale - 0.22f) / 0.68f, 1.0);
        n = push(items, n, max, PHASE_DRAW_LINE, x0, y0, x1, y1, dots ? 0.007f : 0.004f, hue, alpha);
        if (dots) n = push(items, n, max, PHASE_DRAW_DOT, x0, y0, 0, 0, 0.016f, hue, 0.9f);
    }
    return n;
}

static uint32_t draw(const float *v, double beat, int32_t playing, PhaseDrawItem *items, uint32_t max) {
    (void)playing;
    uint32_t n = 0;
    n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.56f, 0, 0.003f, -1, 0.15f);
    n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.22f, 0, 0.003f, -1, 0.08f);
    n = push(items, n, max, PHASE_DRAW_RING, 0, 0, 0.90f, 0, 0.003f, -1, 0.08f);
    // Where it was, fading inward; then where it is.
    const double t = beat * 4;
    for (int k = 7; k >= 1; k--) n = wave(v, t - k * 0.45, 0.07f + 0.05f * (7 - k), 1 - 0.035f * k, 0, items, n, max);
    return wave(v, t, 0.95f, 1, 1, items, n, max);
}

static const PhasePluginDescriptor descriptor = {
    .api_version = PHASE_PLUGIN_API_VERSION,
    .struct_size = sizeof(PhasePluginDescriptor),
    .id = "live.bleep.phase.gendy",
    .name = "Gendy",
    .vendor = "Phase",
    .version = "1.0.0",
    .description = "Xenakis's dynamic stochastic synthesis: a polygon wave whose breakpoints take random walks, from a shimmering tone to sliding, cracking noise",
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
