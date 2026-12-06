#!/usr/bin/env julia
# Guitar Tuner - Studio Guitar & Bass Tuner built with Therapy.jl + Julia WasmGC YIN DSP
#
# Usage:
#   julia --project=. app.jl dev                  # Development server with HMR
#   julia --project=. app.jl build                # Build standalone static site to dist/
#   julia --project=. app.jl preview --port 4175  # Preview built dist/ locally

if !haskey(ENV, "JULIA_PROJECT")
    using Pkg
    Pkg.activate(@__DIR__)
end

cd(@__DIR__)

using Therapy

# Load pure-Julia YIN DSP engine and register the Web Audio <-> WasmGC HostExtension
include("src/TunerDSP.jl")
include("src/TunerHostExt.jl")
register_tuner_host_extension!()

const BASE_PATH = String(rstrip(get(ENV, "SNAPSHOT_BASE_PATH", ""), '/'))
const ASSET_PREFIX = isempty(BASE_PATH) ? "" : BASE_PATH

const HEAD_EXTRA = """<meta name="description" content="Studio-grade guitar and bass tuner powered by pure-Julia YIN pitch detection compiled to WebAssembly GC with Therapy.jl. Runs 100% locally in your browser.">
    <meta name="theme-color" content="#0A0C0F">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
    <link rel="manifest" href="$(ASSET_PREFIX)/manifest.json">
    <link rel="icon" type="image/svg+xml" href="$(ASSET_PREFIX)/icon.svg">
    <link rel="preconnect" href="https://fonts.googleapis.com">
    <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
    <link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=JetBrains+Mono:wght@400;500;600;700&display=swap" rel="stylesheet">
    <link rel="stylesheet" href="$(ASSET_PREFIX)/styles.css">
    <script>(function(){document.documentElement.setAttribute('data-theme','dark');var ok=false;try{ok=typeof WebAssembly!=='undefined'&&typeof WebAssembly.validate==='function'&&WebAssembly.validate(new Uint8Array([0,97,115,109,1,0,0,0,1,5,1,95,1,120,0]));}catch(_e){ok=false;}if(!ok){document.addEventListener('DOMContentLoaded',function(){var el=document.getElementById('wasmgc-unsupported');if(el)el.classList.remove('hidden');});}})();</script>"""

app = App(
    routes_dir = "src/routes",
    components_dir = "src/components",
    output_dir = "dist",
    base_path = BASE_PATH,
    title = "Guitar Tuner",
    layout = :Layout,
    tailwind = false,
    dark_mode = false,
    prism_languages = String[],
    head_extra = HEAD_EXTRA,
)

# Copy/serve static assets (styles.css, manifest.json, icon.svg)
Therapy.dynamicfiles(app, "static", "")

Therapy.run(app)
