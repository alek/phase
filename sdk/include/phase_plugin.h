/*
 * phase_plugin.h: the Phase native plugin interface.
 *
 * A Phase plugin is a dynamic library (usually packaged as a .phaseplugin bundle) that exports
 * one C function, phase_plugin_entry(). It returns a descriptor per plugin it contains: an
 * effect (processes stereo audio in place) or an instrument (plays notes into stereo audio).
 *
 * The interface is plain C, so plugins can be written in C, C++, Rust, Zig or Swift (with
 * @_cdecl). It is versioned: Phase loads descriptors whose api_version equals the version it
 * was built with, and reads only the first struct_size bytes, so later versions can add
 * fields at the end of PhasePluginDescriptor without breaking older plugins.
 *
 * Threading and real-time rules
 *   - process(), note_on(), note_off(), all_notes_off(), set_param() and set_transport() run on
 *     the audio thread. They must not allocate or free memory, take locks that another thread
 *     can hold, do file or network I/O, log, or call into Objective-C/Swift runtimes. Do the
 *     work in a bounded number of operations per frame.
 *   - create() and destroy() may also be called on the audio thread (when the project changes),
 *     so keep them quick: allocate what the instance needs up front, nothing more.
 *   - reset() clears state (delay lines, envelopes, voices) without reallocating.
 *   - Everything an instance touches belongs to that instance: two instances of one plugin may
 *     run at the same time on different tracks. Global state must be read-only.
 *   - Never let NaN, infinity or denormals into the output; Phase does not clean them up.
 *
 * Audio
 *   - Non-interleaved 32-bit float stereo, nominal level 1.0 = 0 dBFS. `frames` is at most the
 *     max_frames given to create() (Phase currently uses blocks of 32 frames).
 *   - Effects process left/right in place.
 *   - Instruments OVERWRITE left/right with their output (the buffers hold garbage on entry).
 *     Notes arrive before the process() call of the block they start in.
 *
 * Parameters
 *   - Each parameter has a stable string id (saved in projects, used by Claude over MCP: keep it
 *     short, no spaces), a display name, a range and a default. Values reach the plugin through
 *     set_param(index) as floats in [min, max]. Phase calls set_param for every parameter right
 *     after create(), and again whenever a value changes.
 *   - step > 0 makes a stepped parameter (1 = integers). With labels (one per step from min to
 *     max), it is a choice: labels[i] names the value min + i * step.
 *   - PHASE_PARAM_LOG shows the parameter on a logarithmic knob (frequencies, times); min must
 *     be > 0.
 */
#ifndef PHASE_PLUGIN_H
#define PHASE_PLUGIN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PHASE_PLUGIN_API_VERSION 1

#if defined(_WIN32)
#define PHASE_PLUGIN_EXPORT __declspec(dllexport)
#else
#define PHASE_PLUGIN_EXPORT __attribute__((visibility("default")))
#endif

typedef enum PhasePluginKind {
    PHASE_PLUGIN_EFFECT = 0,
    PHASE_PLUGIN_INSTRUMENT = 1,
} PhasePluginKind;

enum {
    /* Show on a logarithmic knob. */
    PHASE_PARAM_LOG = 1u << 0,
};

typedef struct PhaseParam {
    const char *id;            /* stable identifier, e.g. "cutoff" */
    const char *name;          /* display name, e.g. "Cutoff" */
    const char *unit;          /* "Hz", "dB", "ms", "%" or "" (may be NULL) */
    float min;
    float max;
    float def;                 /* default value */
    float step;                /* 0 = continuous; 1 = integers */
    uint32_t flags;            /* PHASE_PARAM_* */
    const char *const *labels; /* NULL, or one label per step (choice parameters) */
    const char *help;          /* one line shown in tooltips and to Claude (may be NULL) */
} PhaseParam;

/* An instance is whatever create() returns; Phase hands it back to every other call. */
typedef void PhaseInstance;

typedef struct PhasePluginDescriptor {
    uint32_t api_version;      /* PHASE_PLUGIN_API_VERSION */
    uint32_t struct_size;      /* sizeof(PhasePluginDescriptor) */

    const char *id;            /* unique, reverse-DNS: "com.example.wavefolder" */
    const char *name;          /* "Wavefolder" */
    const char *vendor;        /* "Example Audio" */
    const char *version;       /* "1.0.0" */
    const char *description;   /* one line: what it does (may be NULL) */
    uint32_t kind;             /* PhasePluginKind */

    uint32_t param_count;
    const PhaseParam *params;

    /* Required. */
    PhaseInstance *(*create)(double sample_rate, uint32_t max_frames); /* NULL on failure */
    void (*destroy)(PhaseInstance *self);
    void (*reset)(PhaseInstance *self);
    void (*set_param)(PhaseInstance *self, uint32_t index, float value);
    void (*process)(PhaseInstance *self, float *left, float *right, uint32_t frames);

    /* Instruments: required. Effects: NULL. Pitch is a MIDI note (60 = middle C), velocity 0..1.
       A pitch may be struck again before it is released; note_off releases every voice on it. */
    void (*note_on)(PhaseInstance *self, int32_t pitch, float velocity);
    void (*note_off)(PhaseInstance *self, int32_t pitch);
    void (*all_notes_off)(PhaseInstance *self);

    /* Optional (may be NULL). Called before each process() with the song tempo, the transport
       position in beats at the block's first frame, and whether the transport is playing. */
    void (*set_transport)(PhaseInstance *self, double tempo, double beat, int32_t playing);
} PhasePluginDescriptor;

/* The one symbol a plugin library exports. Return the descriptor at `index` (0, 1, ...) and NULL
   past the last. Descriptors and everything they point to must stay valid while the library is
   loaded (use static storage). */
PHASE_PLUGIN_EXPORT const PhasePluginDescriptor *phase_plugin_entry(uint32_t index);

typedef const PhasePluginDescriptor *(*PhasePluginEntryFn)(uint32_t index);

#ifdef __cplusplus
}
#endif

#endif /* PHASE_PLUGIN_H */
