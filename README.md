# Phase

A native macOS synthesizer studio you can compose in by hand or hand over entirely to an AI agent over MCP.

- **Eleven synthesis engines** sharing one voice architecture: Analog (PolyBLEP oscillators, sub, noise, 7-voice unison), Wavetable (six morphing band-limited tables), 4-operator FM (8 algorithms, per-operator envelopes, feedback), Additive (16 partials, tilt, even/odd, stretch), Pluck (Karplus-Strong), Modal (struck bar/bell/glass/membrane/string/tube resonators), a synthesized GM drum kit, plus:
  - **Poly**, an analog poly in the style of the Alesis Andromeda A6: two oscillators per voice with saw, triangle, pulse and sine mixed at once, a sub and PWM LFO on each, hard/soft sync, linear FM, ring mod, white/pink noise, 8-stack unison and analog drift, into a 2-pole multimode and a 4-pole lowpass filter (series, parallel or split), with two 7-stage envelopes.
  - **Piano**, a physically modelled acoustic piano: a felt hammer (contact time and stiffness follow velocity) striking one to three detuned stiff strings per note, with inharmonic partials, stretch tuning, two-stage decay, dampers (none in the top octaves), a sustain pedal with half-pedalling, sympathetic string resonance, soundboard and hammer noise. Models: grand, upright, felt and honky-tonk. The strings sound through a synthesized soundboard response, a different one at each microphone, and loud bass notes carry phantom partials.
  - **E-Piano**, a physically modelled Rhodes (Suitcase, Stage, Mark II, Dyno) and Wurlitzer 200A: the hammer sets a tine and its tone bar ringing, with the tine's bell partial; the electromagnetic pickup's nonlinear field gives the bark and growl that rise with velocity, and the voicing sets how hollow or round it is. Dampers, sustain pedal, preamp tone and drive, and the Suitcase's stereo tremolo.
  - **Bass**, a monophonic analog bass in the style of the Moog Taurus: two drifting VCOs a few cents apart, a sine sub, Reese-style unison, overdrive into a nonlinear 4-pole transistor ladder with its own contour, and a low-end boost.
- **Acoustic drum kit** for breakbeats, besides the drum machine: modelled heads with pitch sag, snare wires that rattle with the head (audible on ghost notes), hats, ride (ping, wash and bell), crash, toms, tambourine and shaker; whole-kit pitch like a sped-up break, a room, and old-sampler crunch.
- **Hall** (a lush modulated feedback-delay-network reverb with predelay and long tails) and **Ensemble** (a string-machine chorus) effects.
- **Templates**: File › New from Template › Atmospheric Drum & Bass starts an LTJ Bukem-style sketch (Rhodes, strings, choir, rolling sub, break, ride and shaker) at 170 BPM. **Nephos** is a finished piece of stochastic music, after Xenakis, for the five instruments that come with Phase. Its six sections are Nephos, Sieves, Arborescences, Storm, Crystal and Coda, about five and a half minutes. All its pitches come from one sieve, and its clips only hold chords: the instruments make the music from them.
- **Shared voice section**: multimode filter (12/24 dB SVF, ladder, HP, BP, notch) with drive, key tracking and envelope; amp and mod envelopes; two tempo-syncable LFOs; a 6-slot modulation matrix; poly/mono/legato modes with glide.
- **Effects** on every track and the master bus: drive, bitcrush, chorus, phaser, tempo-synced delay, reverb, 3-band EQ, compressor, autofilter, limiter and stereo width, plus production tools: a 6-band parametric EQ (24 dB/oct cuts, stereo/mid/side), 3-band multiband compressor, glue bus compressor with sidechain high-pass and parallel mix, de-esser, oversampled tape saturation, exciter, transient shaper, gate, oversampled clipper, and a utility strip (gain, balance, polarity, mono, DC filter). A safety limiter sits on the master.
- **Plugin chains**: any Audio Unit effect installed on your Mac (Effects tab → Add effect → Audio Units) can go on any track or the master bus, mixed in with the built-in effects. "Open editor" shows the plugin's own window, and its settings are saved with the project and used in exports.
- **Phase plugins**: write your own instruments and effects against a small C interface ([`sdk/`](sdk/README.md)) in C, C++, Rust or Swift, and drop the `.phaseplugin` bundle in `~/Library/Application Support/Phase/Plugins`. Effects appear under Add effect → Phase Plugins on any chain; instruments under Synth → Plugins, with their parameters as knobs. Reload Plugins picks up rebuilt ones without restarting. The SDK ships with a wavefolder, an FM instrument and a tempo-synced template. A plugin can also draw a live picture of itself: it shows beside the plugin's main controls in the Synth tab, and **Open** fills the window with the picture and every parameter, grouped into sections.
- **Instruments that come with Phase** (built as plugins, in [`plugins/`](plugins)). Each draws a live picture of what it plays, and all of them except Gendy play by themselves in time with the song, from the notes a clip holds (a clip's velocity sets how loud).
  - **Phyllotaxis Moiré**: seeds sit on a sunflower spiral, and a second spiral turns against the first. Arms sweep around in time with the song and play every seed they pass where the two spirals line up, so the moiré fringes become the rhythm. Inner seeds play low and outer seeds high. Its sounds are glass FM, plucked string, mallet and soft sine, with a ping-pong echo.
  - **Sieve**: Xenakis's sieves. Residue classes ("every 3rd sixteenth", "every 8th from the 5th") combine by union, intersection, symmetric difference and subtraction into a rhythm that repeats only after the classes' common multiple. A second sieve picks pitches from a ladder of semitones, quarter tones or third tones. It strikes mistuned metal bars (like the sixxen of Pléïades), wood, skins or a gong, louder where classes coincide.
  - **Gendy**: dynamic stochastic synthesis, as in Gendy3. The wave is a polygon whose breakpoints take random walks (Cauchy, logistic, arcsine and other distributions) between mirrors. Small steps give a shimmering tone; large ones tear it into noise, and letting the durations walk makes the pitch slide and crack.
  - **Kinetic Gas**: a cloud of glissandi after Pithoprakta. Events arrive as a Poisson process, pitched on a bell curve. Sliding speeds follow the Maxwell–Boltzmann distribution, so a higher temperature means wilder slides. Gravity condenses the gas onto the held chord. Timbres are arco, pizzicato, col legno and flautando.
  - **Arborescence**: trees of glissandi after Evryali. Each cycle a trunk slides and branches level by level. The tree can be inverted, retrograde (the branches converge) or both, from cycle to cycle. Nodes can land on the held notes or a scale. Timbres are brass, strings, voice and sine.
- **Instrumental and score writing**: piano, prepared piano (bolted, rattling strings), muted piano strings, brass (low brass, horns, trumpet, muted trumpet, swells, a metronomic brass pulse), strings (violins, violas, cellos, bowed bass, col legno, scraped strings), baritone sax, timpani and concert bass drum, and struck, bowed and scraped steel (beam, anvil, sheet metal, bowed cymbal, metal tapping). The modal engine models them, with strike, bow and scrape excitation, string stiffness and rattle. **Add track → Ensemble** adds a whole seated, balanced ensemble with hall reverb (industrial chamber, brass choir, string orchestra, minimalist). In the piano roll, **Develop** appends variations of the clip's motif (step up or down in the track's key, inversion, retrograde, augmentation, sequence), turns it into a steady pulse, or shapes a crescendo.
- **Mastering**: the master column of the Effects tab shows loudness while playing (momentary, short-term and integrated LUFS, true peak, limiter reduction). **Add chain** puts a parametric EQ with a sub cut, a glue compressor, a gentle multiband, stereo width with mono bass, and a lookahead limiter on the master. **Match loudness** renders the song, measures it and sets the limiter so it lands on a target: -14 LUFS for Spotify/YouTube, -16 for Apple Music, louder for club masters. Export writes 24-bit, or 16-bit with noise-shaped dither, at 48 or 44.1 kHz.
- **Composition**: an arrangement timeline with clips, a piano roll, a loop region, undo/redo, save/open (JSON), and 24-bit WAV export.
- **MIDI out per track**: send any track's notes to a hardware synth, interface, IAC bus or another app on its own channel, picked straight from the track header (sample-timed, latency-compensated), with or without the internal synth. Phase also publishes a "Phase Virtual Out" port so a DAW can record it. Mute and solo apply to MIDI as well.
- **Harmony map**: the Harmony tab opens on the selected track's own harmony, centered on the chord it plays (or the chord sounding under it) in the track's key. Chords inside the key are lit and labeled with their numeral; chords outside it are dimmed, and the inspector names the keys they lead to. It maps every chord reachable from there. Distance from the center is how many semitones the voices move, and the angle is the root's place on the circle of fifths, with P/L/R moves marked. Click a chord to hear it voice-led from where you are, double-click to move there, and write the path you walked into a clip. Next to the map are the scales that fit the chord; pick one to highlight the chords inside it. "From playhead" and Follow read the harmony out of the song itself. Switch the Harmony tab to **fretboard** to see the selected track's instrument (guitar in several tunings, 4- or 5-string bass, ukulele) with every note that fits what the other tracks are playing: roots, chord tones, scale tones and avoid notes. The scale comes from the song unless you pick one, and Follow keeps it in step as the song plays. Claude can drive it too: after reading the song's actual chords (`analyze_harmony`), it writes a track's harmony chart (chords at song beats, each with a scale to play) with `set_fretboard`, and the fretboard follows that chart as the song plays.
- **About**: every track has an About page with its key and why: how the part sits against the other tracks' chords, borrowed or outside notes, modulations and its role. Claude writes it whenever it creates or rewrites a part (or on request with "Ask Claude to explain"), and you can edit it. Next to it, the page shows which keys the notes actually fit and how the part relates to the rest of the song.
- **Record**: the Record tab lists every input channel of your audio interface with a meter and an arm switch. Arming a channel gives it its own audio track, and ⌘R (or the red button) records all armed inputs at once while the song plays and the sequenced MIDI goes out to your gear. Each channel is saved as its own mono WAV file, and the takes are placed on the timeline in sync with the notes that triggered them. MIDI tracks can be armed too. Each one listens to one MIDI channel (or any), so several devices or channels record onto separate tracks in a single pass. **Calibrate** measures your setup's real round trip: it plays a few notes through a track's MIDI output and listens on an input, so the synth's own delay is cancelled. Takes are saved next to the saved project, or in ~/Music/Phase/Recordings. To print external synths, tell each input which MIDI track's synth is plugged into it ("from Bass" on the input). **Arm synths** then arms all of them at once. During the take those MIDI tracks always play, and afterwards they're muted so the part isn't heard twice (turn off "mute MIDI after" to keep them). With the loop on, a take wraps with the loop and every pass is laid onto the loop region, keeping the last pass, so the recorded audio loops exactly like the MIDI. Record two passes for a seamless loop: the second one starts with the first one's release tail. A guitar or mic on a plain input records the same way, aligned to the song. Each audio track records from its own interface and channel: click its input button to pick any connected interface (a USB interface such as an M-Audio M-Track, the built-in mic…). Tracks on different interfaces record together in one take. An audio track can also be added with no input (Add track → Audio track) and given one later, from its input button or from an input in the Record tab ("→ track" on each input).
- **Audio editing**: click a recorded (or imported, File › Import Audio…) clip to edit it on the notes tab. Clip gain and fades apply at playback; split at the playhead, and drag or `trim_clip` the edges in and out without moving the audio. Processing writes a new file and keeps the original, so every step undoes: remove DC, high-pass, remove hum (50/60 Hz and harmonics), remove clicks, spectral noise reduction (learned from the quietest part or a range you give), low-pass, normalize, strip silence, trim silence, time stretch (pitch kept), pitch shift (length kept), varispeed, reverse, invert, consolidate, and rendering any effect into the clip (with a tail for reverbs). **Analyze** measures peak, RMS, noise floor, DC, clipping, hum and edge silence. The clip's right-click menu has the same steps.
- **Count-in**: the metronome button next to record sets 1, 2 or 4 bars of clicks before a take starts from a stopped transport; the position display counts down.
- **Buses and glitch**: route tracks into a submix bus (right-click a track › Output, or the buses list on the Effects tab) to run them through their own chain before the master. The **Glitch** effect works on any chain, and on a bus it glitches just that group while the rest stays clean. Locked to the song's grid and seeded (the same seed repeats exactly), each step may start a stutter (accelerating, pitching, decaying repeats), reverse, tape stop, varispeed jump, scatter to an earlier step, frozen grain, rhythmic chop, crush, resonant filter sweep or dropout, with 33 parameters for weights, lengths, ranges, chaos, crossfade and mix. "Glitch Bus from…" makes one in a click.
- **Chords**: the song's chords are read from the notes as a lead sheet writes them (Fm9, D♭maj9, G7(♭9), C/E, with passing notes and walking bass ignored) and shown in a **chord lane** above the tracks (View › Show Chord Lane, ⌥⌘K; click a chord to play from it). The Notes tab's **piano roll | sheet** switch keeps the piano roll as the default, with the song's chords in a strip above the grid and a **chord stamp** that places a whole chord (m9, maj7, 13, sus4…) rooted on the clicked note. **Sheet** shows the track as wrapped sheet music: chords over the notation (lead sheet), notation alone, or a chord chart, with the song's or the part's own chords, low parts written 8vb. Both views follow the playhead: they open on it, turn to the clip or line it's in while playing, and a click on the sheet moves it. Claude reads the same chords with `get_chords`.
- **Score view**: the "timeline | score" switch above the track list (⌥⌘E) shows pitched tracks as staff notation aligned with the ruler: treble, bass or grand staff, key signatures spelled in the key (and changing with the sections), ties, beams, dots and rests. Click a note to open its clip.
- **Song form**: mark sections (Intro, Verse, Drop…) on the lane above the ruler, or lay out a whole form at once. Each section can set its own tempo (or ramp it across the section), meter, groove and key; the ruler, grid, clock and exports follow. The **Song** tab edits them.
- **Groove**: swing (8th or 16th, up to a hard shuffle), MPC-style swing, push or lay back, humanized timing and velocity, and accents, per section, from presets or by hand. Each track sets how much it follows (a straight bass under swung drums). The written notes stay on the grid.
- **Key graph**: describe the key changes the song may make as a state machine on the Song tab: keys, the moves between them (with their names and pivot chords) and weights. Suggest builds one around a key; Walk gives the sections keys along it; a section key change the graph doesn't allow is flagged on the timeline.
- **Harmonization**: right-click a track › Harmonize (or the piano roll's Harmonize menu) writes a linked harmony track in thirds, sixths, fifths, octaves, chords under the melody or a counter-melody, in each section's key. Key lock greys out notes outside the key at each point of the song and snaps entered notes into it.
- **Click to cue**: click the ruler or any empty spot on a track lane to move the playhead; Play starts from there.
- **Play live**: a connected MIDI keyboard plays the selected track. Without one, the computer keyboard does (A–' for white keys, W E T Y U O P for black keys, Z/X to shift octaves, C/V for velocity), and held notes light up on the on-screen keyboard and the piano roll.
- **Play with Basel**: Basel (the motion design app) links to Phase over MCP and plays in sync. Play, stop and seek in either app move both, started on the same instant of the Mac's host clock. `sync_clock` reports the transport against that clock and starts playback at a given host time, to the sample.
- **MCP server built in**: 78 tools give an agent full control, from sound design through arrangement and audio editing to mixing and export.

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
| Song | `new_project`, `set_song`, `transport`, `sync_clock`, `history`, `save_project`, `open_project` |
| Tracks & sound | `add_track`, `update_track`, `remove_track`, `duplicate_track`, `unmute_all`, `set_synth` |
| MIDI | `list_midi_devices`, `set_midi_output` |
| Effects | `add_effect`, `update_effect`, `remove_effect`, `list_plugins`, `add_plugin`, `plugin_params`, `reload_plugins` (target: a track, a bus or the master; `add_effect` kind `native` for Phase plugins) |
| Buses | `add_bus`, `update_bus`, `remove_bus`, `route_track`, `glitch_submix` |
| Song form | `get_form`, `set_sections`, `add_section`, `update_section`, `remove_section`, `set_groove`, `track_groove` |
| Keys | `set_key_graph`, `add_key_transition`, `remove_key_transition`, `suggest_key_graph`, `walk_key_graph`, `harmonize`, `set_scale_lock` |
| Audio editing | `import_audio`, `analyze_audio_clip`, `process_audio` (normalize, denoise, dehum, declick, filters, strip/trim silence, stretch, pitch, speed, reverse, render an effect, consolidate), `edit_audio_clip` (gain, fades), `trim_clip`, `split_clip` |
| Composition | `add_ensemble`, `develop_motif` (motif variations, diatonic in a scale), `add_pulse` (metronomic pulses and ostinatos: accents, crescendo, accelerating rate, additive process), `transform_notes` (invert, dynamics ramps) |
| Mastering | `master` (add_chain, match_loudness, meters), `analyze_mix` (LUFS, true peak), `export_audio` (bit_depth, sample_rate) |
| Clips & notes | `add_clip`, `update_clip`, `duplicate_clip`, `remove_clip`, `add_notes`, `remove_notes`, `add_chords`, `add_drum_pattern`, `transform_notes`, `play_notes` |
| Harmony | `analyze_harmony`, `explore_harmony`, `get_fretboard`, `set_fretboard` |
| Recording | `list_audio_inputs`, `set_audio_input`, `add_audio_track`, `arm_track`, `record` (count_in_bars), `calibrate_recording` |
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
