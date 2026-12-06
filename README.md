# Guitar Tuner

A studio guitar and bass tuner built with [Therapy.jl](https://github.com/GroupTherapyOrg/Therapy.jl) and pure-Julia YIN pitch detection compiled to WebAssembly GC (`WasmTarget.jl`).

Live app: [https://tuner.snapshot.show/](https://tuner.snapshot.show/) (also at [https://dale-black.snapshot.show/guitar-tuner/](https://dale-black.snapshot.show/guitar-tuner/))

## What runs where

- **Pitch detection and tuning math (compiled Julia WasmGC)**: `src/TunerDSP.jl` implements the YIN difference function, cumulative mean normalized difference (CMNDF), full-valley threshold search, raw-difference parabolic sub-sample interpolation (under 0.5 cents error across guitar and 4-string bass frequencies), attack-transient rejection, needle damping, and in-tune lock tracking.
- **Interactive UI state (Therapy.jl `@island` signals)**: `src/components/GuitarTuner.jl` drives tuning presets, A4 calibration (`432-448 Hz`), Arc vs. Strobe meter mode, dark and light studio themes, string peg locking, and reference tone toggles reactively inside the same WasmGC bundle.
- **Audio I/O bridge (`src/TunerHostExt.jl`)**: Uses `Therapy.HostExtension` to connect the browser Web Audio API (`getUserMedia` with echo cancellation, noise suppression, and auto gain disabled) and a HiDPI Canvas2D gauge to the compiled Julia WasmGC `tuner_tick` export. Audio never leaves your device.

## Tuning presets

- Standard (`E A D G B E`)
- Drop D (`D A D G B E`)
- Half-Step Down (`Eb Ab Db Gb Bb Eb`)
- Open G (`D G D G B D`)
- DADGAD (`D A D G A D`)
- Open D (`D A D F# A D`)
- Bass 4-String (`E A D G`)
- Chromatic (all 12 semitones)

## Run locally

```bash
# Run pure-Julia YIN DSP accuracy tests
julia --project=. test/runtests.jl

# Start local Therapy.jl dev server with HMR
julia --project=. app.jl dev

# Build static bundle to dist/
bash build.sh
```

## Browser support

Requires WebAssembly GC (`WasmGC`) with `wasm:js-string` builtins (Chrome 130+, Firefox 134+, Edge 130+, Safari 26.2+).
