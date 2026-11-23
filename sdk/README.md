# Phase plugin SDK

Phase plugins are instruments and effects in a small dynamic library with a plain C interface.
They run inside Phase's engine like the built-in ones: on any track, bus or the master, in
playback and in exports. Their parameters become knobs in the app, are saved with the project,
and Claude can set them over MCP.

```
sdk/
  include/phase_plugin.h   the whole interface (one header)
  examples/wavefolder/     effect: sine wavefolder with symmetry, tone and mix
  examples/tines/          instrument: 16-voice two-operator FM (tines, bells, reeds)
  examples/template/       start here: a tempo-synced tremolo using every effect feature
  Makefile                 builds universal .phaseplugin bundles
```

The instruments that come with Phase live in [`../plugins`](../plugins) and use the same
interface: `make -C sdk SRC=../plugins PLUGINS="phyllotaxis sieve"` builds those, and the app build puts
them all in `Phase.app/Contents/PlugIns`, which Phase searches first.

## Build and install

You need the Xcode command line tools (`xcode-select --install`).

```sh
make -C sdk            # builds sdk/build/Wavefolder.phaseplugin, Tines.phaseplugin, Template.phaseplugin
make -C sdk install    # copies them to ~/Library/Application Support/Phase/Plugins
```

In Phase, open **Effects › Add effect › Phase Plugins › Reload Plugins** (or ask Claude to call
`reload_plugins`). Effects are listed in that menu; instruments are in the **Synth** tab's
**Plugins** menu.

Phase looks for plugins in:

- `~/Library/Application Support/Phase/Plugins` (**Show Plugins Folder** in the same menus)
- every folder in `PHASE_PLUGIN_PATH` (colon-separated), handy while developing:
  `PHASE_PLUGIN_PATH=$PWD/sdk/build /Applications/Phase.app/Contents/MacOS/Phase`

A plugin is either a bundle (`Name.phaseplugin/Contents/MacOS/Name`, with an `Info.plist`) or a
plain `.dylib`. Build for both `arm64` and `x86_64` so it loads on every Mac.

## Writing one

Copy `examples/template` to a new folder, add the folder name to `PLUGINS` in the Makefile, and
change:

1. **The descriptor.** `id` must be unique and stable, reverse-DNS (`com.you.shimmer`): projects
   store it. `kind` is `PHASE_PLUGIN_EFFECT` or `PHASE_PLUGIN_INSTRUMENT`.
2. **The parameters.** Each has a stable string `id` (projects and Claude refer to it: short,
   no spaces), a display `name`, `unit`, `min`/`max`/`def`, and optionally:
   - `step` (1 = integers),
   - `labels` (one per step, which makes a choice, like the template's note values),
   - `PHASE_PARAM_LOG` for frequencies and times,
   - a `help` line, shown as a tooltip and to Claude.
3. **The callbacks.**

| Callback | When | Notes |
|---|---|---|
| `create(sample_rate, max_frames)` | when a chain or track gets the plugin | Allocate everything here. May run on the audio thread, so be quick. Return NULL on failure. |
| `destroy(self)` | when it's removed | Free what `create` allocated. |
| `reset(self)` | to clear state | Delay lines, envelopes, voices. No allocation. |
| `set_param(self, index, value)` | after `create` for every parameter, then on every change | `value` is already within `[min, max]` and snapped to `step`. |
| `process(self, left, right, frames)` | every block, at most `max_frames` (32 today) | Effects work in place. Instruments **overwrite** both buffers with their output. |
| `note_on` / `note_off` / `all_notes_off` | instruments only | Delivered before the `process` call of the block they fall in. MIDI pitch, velocity 0–1. A pitch can be struck again before release, and `note_off` releases every voice on it. |
| `set_transport(self, tempo, beat, playing)` | optional, before each `process` | Song tempo in BPM, the transport position in beats at the block's first frame, and whether it's playing. Use it for tempo-synced effects. |

### Sections, the compact view and pictures

These are optional, and plugins without them work as before.

- **`param_groups`**: one section name per parameter. Phase's full view groups the parameters under these names.
- **`PHASE_PARAM_MAIN`** (in a parameter's `flags`): the parameter also shows in the compact view, in
  the Synth tab, next to the picture. Pick the handful you reach for most.
- **`draw(params, beat, playing, items, max_items)`**: the plugin's picture, as dots, lines and rings
  (`PhaseDrawItem`) in a square from -1 to 1, y up. A negative `hue` uses the track's colour.
  Phase calls it on the main thread whenever the playhead moves, **without an instance**, so the
  picture must follow from the parameter values (passed by index) and the position alone. A
  plugin that sequences itself from the transport (see `set_transport`) can then draw exactly
  what it plays. `plugins/phyllotaxis` is a complete example; `plugins/sieve`, `gas` and `arbor` follow the same pattern, and `plugins/gendy` is a playable instrument that draws.

These fields come after `set_transport` in the descriptor. Phase reads them only when
`struct_size` covers them, so libraries built against the earlier header still load.

### Real-time rules

`process`, `set_param`, the note calls and `set_transport` run on the audio thread. In them:

- **Don't** allocate or free memory, take locks, do file or network I/O, log, or call into the
  Objective-C or Swift runtime.
- Keep the work per sample bounded, and smooth parameter changes so knob moves don't click.
- Never output NaN, infinity or denormals.

Instances are independent: the same plugin can run on several tracks at once, so keep all state
in the instance and treat globals as read-only.

### Several plugins in one library

`phase_plugin_entry(index)` is called with 0, 1, 2… until it returns NULL. Return a different
descriptor for each index.

### Other languages

The header is plain C99, so any language with a C ABI works.

- **C++:** include the header (it has `extern "C"` guards) and add `.cpp` files to the
  plugin's folder; the Makefile compiles them with clang.
- **Rust:** a `cdylib` crate exporting
  `#[no_mangle] pub extern "C" fn phase_plugin_entry(index: u32) -> *const PhasePluginDescriptor`,
  with `#[repr(C)]` structs mirroring the header (bindgen generates them). Build both
  architectures and `lipo -create` them into `Name.phaseplugin/Contents/MacOS/Name`.
- **Swift:** a dynamic library exporting `@_cdecl("phase_plugin_entry")`. The real-time rules
  still apply, and Swift makes allocation easy to do by accident.

## Versions and reloading

`PHASE_PLUGIN_API_VERSION` is 1. Phase loads only descriptors with its own version, and checks
`struct_size`, so future versions can add fields at the end of `PhasePluginDescriptor`.
Libraries with the wrong version, a missing `phase_plugin_entry`, missing required callbacks or
a duplicate id are skipped. `list_plugins` (MCP) reports why under `native_errors`.

**Reload Plugins** (or `reload_plugins`) rescans the folders. A library whose file changed is
loaded again from a fresh copy, and tracks and chains using it switch to the new code
straight away. Old copies stay loaded until Phase quits, because instances of them may still
be running. That costs a little memory per rebuild, so restart after long sessions of edits.

If a project uses a plugin that isn't installed, nothing breaks. A missing effect passes audio
through and its card says so. A missing instrument's track is silent. Both work again once the
plugin is installed.

## Signing

The `Makefile` signs bundles ad hoc (`codesign -s -`). That is enough for Apple silicon and for
Phase, which turns off library validation so it can load plugins from other developers. To
share a plugin, sign it with your Developer ID.

## Using plugins from Claude (MCP)

- `list_plugins`: Audio Units, plus native plugins with every parameter (range, unit,
  choices).
- `add_effect` with `{"target": "Bass", "kind": "native", "plugin": "Wavefolder", "params": {"drive": 18}}`.
- `add_track` with `{"plugin": "Tines"}`, or `set_synth` with `{"track": "Keys", "plugin": "Tines"}`.
  Instrument parameters are set as `set_synth` params `{"plugin.character": "bell", "plugin.index": 6}`.
- `update_effect` changes effect parameters by id. `reload_plugins` rescans.
