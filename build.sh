#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

# Build standalone Therapy.jl WasmGC Guitar Tuner into dist/
julia --project=. app.jl build
