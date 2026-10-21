# Phase

A native macOS synthesizer studio you can compose in by hand or hand over entirely to an AI agent over MCP.

- **Seven synthesis engines** sharing one voice architecture: Analog (PolyBLEP oscillators, sub, noise, 7-voice unison), Wavetable (six morphing band-limited tables), 4-operator FM (8 algorithms, per-operator envelopes, feedback), Additive (16 partials, tilt, even/odd, stretch), Pluck (Karplus-Strong), Modal (struck bar/bell/glass/membrane/string/tube resonators), and a synthesized GM drum kit.
- **Shared voice section**: multimode filter (12/24 dB SVF, ladder, HP, BP, notch) with drive, key tracking and envelope; amp and mod envelopes; two tempo-syncable LFOs; a 6-slot modulation matrix; poly/mono/legato modes with glide.
- **Effects** on every track and the master bus: drive, bitcrush, chorus, phaser, tempo-synced delay, reverb, 3-band EQ, compressor, autofilter. A safety limiter sits on the master.
- **Composition**: an arrangement timeline with clips, a piano roll, a loop region, undo/redo, save/open (JSON), and 24-bit WAV export.
- **MIDI out per track**: send any track's notes to a hardware synth, interface, IAC bus or another app on its own channel (sample-timed, latency-compensated), with or without the internal synth. Phase also publishes a "Phase Virtual Out" port so a DAW can record it. Mute and solo apply to MIDI as well.
- **Click to cue**: click the ruler or any empty spot on a track lane to move the playhead; Play starts from there.
- **Play live**: a connected MIDI keyboard plays the selected track. Without one, the computer keyboard does (A–' for white keys, W E T Y U O P for black keys, Z/X to shift octaves, C/V for velocity), and held notes light up on the on-screen keyboard and the piano roll.
- **MCP server built in**: 34 tools give an agent full control, from sound design through arrangement to mixing and export.

## Build

Requires macOS 15+ and Xcode 16+ (Swift 6 toolchain).

```sh
scripts/build-app.sh            # → build/Phase.app (universal: arm64 + x86_64)
scripts/build-app.sh --install  # also copies it to /Applications
scripts/build-app.sh --dist     # also packages build/dist/Phase-<version>.dmg and .zip
swift test -c release           # DSP, model and end-to-end MCP tests
```

## Website

`site/` is the landing page served at https://phase.bleep.live, with the download bundles from `build/dist`. `scripts/deploy-site.sh --build` rebuilds the bundles and rsyncs everything to the server. The first time, it uploads `scripts/server/setup-phase-site.sh`, which has to be run once on the server with sudo to create the nginx site and certificate.

## Connect an agent

**Built in:** press ⌘K (or click "claude" in the transport bar) to open Claude Code in a second window, tiled beside the studio by the golden ratio (⌥⌘K re-tiles). It runs your installed `claude` CLI with your existing login in `~/Documents/Phase`, already connected to this studio's MCP server with the Phase tools pre-approved. Closing the window keeps the session; "Resume" continues the last conversation and "New" starts fresh.

**Your own terminal:** Phase serves MCP over Streamable HTTP on `http://127.0.0.1:7341/mcp` (loopback only) while it is running.

**Claude Code**

```sh
claude mcp add --transport http phase http://127.0.0.1:7341/mcp
```

**Claude Desktop / stdio clients**: point the client at the bundled bridge, which forwards stdio to the app and launches Phase if it isn't running:

```json
{ "mcpServers": { "phase": { "command": "/Applications/Phase.app/Contents/MacOS/phase-mcp" } } }
```

Set `PHASE_MCP_PORT` (for the app and the bridge) to use a different port. The Agent tab in the app shows the exact commands and a live log of every tool call.

## Tools

| Area | Tools |
|---|---|
| Inspect | `get_project`, `get_track`, `get_clip`, `describe_synth`, `list_presets` |
| Song | `new_project`, `set_song`, `transport`, `history`, `save_project`, `open_project` |
| Tracks & sound | `add_track`, `update_track`, `remove_track`, `duplicate_track`, `unmute_all`, `set_synth` |
| MIDI | `list_midi_devices`, `set_midi_output` |
| Effects | `add_effect`, `update_effect`, `remove_effect` |
| Clips & notes | `add_clip`, `update_clip`, `duplicate_clip`, `remove_clip`, `add_notes`, `remove_notes`, `add_chords`, `add_drum_pattern`, `transform_notes`, `play_notes` |
| Render | `analyze_mix`, `export_audio` |

Some details:
- `set_synth` takes dotted parameter paths (`filter.cutoff`, `fm.ops.1.ratio`, `mod.0.destination`). Paths come from the same catalog that generates the synth editor UI, so the UI and the tools always expose the same parameters. Values are validated and clamped.
- `add_chords` understands chord symbols including slash chords, voice-leads between them, and can strum or arpeggiate.
- `add_drum_pattern` takes step strings (`"x...x...X...x..."`) with accents, ghost notes and swing.
- `analyze_mix` renders offline and reports peak/RMS, pre-limiter clipping, band balance and per-track levels, so an agent that can't hear can still mix.

## Layout

```
Sources/PhaseCore/   model, DSP, real-time engine, Studio store, MCP server + tools
Sources/Phase/       SwiftUI app
Sources/phase-mcp/   stdio ↔ HTTP bridge
Tests/               DSP sanity across every engine/preset/filter/effect, MCP end-to-end
```

The audio engine renders in 32-sample control blocks inside an `AVAudioSourceNode`. The UI and MCP edit an immutable `Project` value; each change is compiled into a sorted event snapshot and handed to the audio thread through a command queue the audio thread only ever try-locks, so it never blocks.
