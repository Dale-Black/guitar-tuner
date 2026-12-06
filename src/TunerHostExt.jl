# TunerHostExt.jl - Therapy.jl HostExtension bridging Web Audio I/O <-> Julia WasmGC YIN DSP
#
# Architecture:
#   - Browser JS (`tuner_audio` host module): opens microphone via getUserMedia with
#     echoCancellation/noiseSuppression/autoGainControl disabled, captures 4096-sample
#     Float32 PCM frames from AnalyserNode (or generates realistic synthetic guitar plucks
#     for Demo Pluck mode), and renders the HiDPI Canvas2D Arc Needle / Strobe Ring.
#   - Compiled Julia WasmGC (`phase2_exprs`): pulls raw PCM samples across the zero-JSON
#     host cursor, runs pure-Julia YIN pitch detection (TunerDSP.jl), and publishes
#     smoothed frequency, cents, target string, clarity, and lock status back to the UI.

function _tuner_phase2_exprs(analysis, _sig_idx, _island_mod)
    if !occursin("data-tuner-canvas", analysis.html)
        return (Expr[], Expr[])
    end

    p2 = Expr[
        quote
            @noinline _ta_sample(i::Int32)::Float64 =
                ccall((:sample, "tuner_audio"), Float64, (Int32,), i)
            @noinline _ta_buf_len()::Int32 =
                ccall((:buf_len, "tuner_audio"), Int32, ())
            @noinline _ta_sample_rate()::Float64 =
                ccall((:sample_rate, "tuner_audio"), Float64, ())
            @noinline _ta_publish(
                active::Int32,
                freq::Float64,
                cents::Float64,
                target_hz::Float64,
                rms::Float64,
                clarity::Float64,
                note_idx::Int32,
                octave::Int32,
                str_idx::Int32,
                locked::Int32,
            )::Cvoid = ccall(
                (:publish, "tuner_audio"),
                Cvoid,
                (Int32, Float64, Float64, Float64, Float64, Float64, Int32, Int32, Int32, Int32),
                active, freq, cents, target_hz, rms, clarity, note_idx, octave, str_idx, locked,
            )

            const _TUNER_STATE = Main.create_empty_tuner_state()

            Base.@ccallable "tuner_tick" function _tuner_tick()::Int32
                @noinline
                st = _TUNER_STATE
                Main.ensure_tuner_buffers!(st)
                n = _ta_buf_len()
                if n > Int32(Main.TUNER_BUF_LEN)
                    n = Int32(Main.TUNER_BUF_LEN)
                end
                if n < Int32(256)
                    _ta_publish(Int32(0), 0.0, 0.0, 0.0, 0.0, 0.0, Int32(-1), Int32(0), Int32(-1), Int32(0))
                    return Int32(0)
                end
                sr = _ta_sample_rate()
                pcm = st.pcm
                i = Int32(1)
                while i <= n
                    @inbounds pcm[i] = _ta_sample(i - Int32(1))
                    i += Int32(1)
                end
                active = Main.update_tuner_state!(st, n, sr)
                locked = st.lock_frames >= Int32(10) ? Int32(1) : Int32(0)
                _ta_publish(
                    active,
                    st.smooth_freq,
                    st.smooth_cents,
                    st.last_target_hz,
                    st.smooth_rms,
                    st.last_clarity,
                    st.last_note_idx,
                    st.last_octave,
                    st.last_string_idx,
                    locked,
                )
                return active
            end

            Base.@ccallable "tuner_set_preset" function _tuner_set_preset(p::Int32)::Nothing
                @noinline
                st = _TUNER_STATE
                if p >= Int32(0) && p < Main.PRESET_COUNT
                    st.preset = p
                    st.locked_string = Int32(-1)
                    st.hold_frames = Int32(0)
                    st.lock_frames = Int32(0)
                    st.last_note_idx = Int32(-1)
                    st.last_string_idx = Int32(-1)
                end
                return nothing
            end

            Base.@ccallable "tuner_set_a4" function _tuner_set_a4(a4::Float64)::Nothing
                @noinline
                st = _TUNER_STATE
                if a4 >= 420.0 && a4 <= 460.0
                    st.a4_hz = a4
                    st.lock_frames = Int32(0)
                end
                return nothing
            end

            Base.@ccallable "tuner_set_string" function _tuner_set_string(s::Int32)::Nothing
                @noinline
                st = _TUNER_STATE
                st.locked_string = s
                st.lock_frames = Int32(0)
                return nothing
            end

            Base.@ccallable "tuner_reset" function _tuner_reset()::Nothing
                @noinline
                st = _TUNER_STATE
                st.smooth_freq = 0.0
                st.smooth_cents = 0.0
                st.smooth_rms = 0.0
                st.last_clarity = 0.0
                st.last_note_idx = Int32(-1)
                st.last_octave = Int32(0)
                st.last_string_idx = Int32(-1)
                st.last_target_hz = 0.0
                st.hold_frames = Int32(0)
                st.lock_frames = Int32(0)
                st.prev_rms = 0.0
                st.attack_skip = Int32(0)
                return nothing
            end
        end,
    ]

    keep = Expr[
        :(_tuner_tick()),
        :(_tuner_set_preset(Int32(0))),
        :(_tuner_set_a4(440.0)),
        :(_tuner_set_string(Int32(-1))),
        :(_tuner_reset()),
    ]

    return (p2, keep)
end

function _tuner_runtime_js()::String
    return raw"""
(function(){
window.__tw_ext = window.__tw_ext || {};
var NOTE_NAMES = ['C','C♯','D','E♭','E','F','F♯','G','A♭','A','B♭','B'];
var PRESET_MIDI = [
  [40,45,50,55,59,64], // 0 Standard
  [38,45,50,55,59,64], // 1 Drop D
  [39,44,49,54,58,63], // 2 Half-Step Down Eb
  [38,43,50,55,59,62], // 3 Open G
  [38,45,50,55,57,62], // 4 DADGAD
  [38,45,50,54,57,62], // 5 Open D
  [28,33,38,43],       // 6 Bass 4-String
  []                   // 7 Chromatic
];

function midiToHz(m, a4){ return a4 * Math.pow(2, (m - 69) / 12); }

window.__tw_ext.TunerAudio = function(el, io){
  var BUF_LEN = 4096;
  var pcm = new Float32Array(BUF_LEN);
  var sampleRate = 48000;
  var latest = {
    active: 0, freq: 0, cents: 0, targetHz: 0, rms: 0,
    clarity: 0, noteIdx: -1, octave: 0, strIdx: -1, locked: 0,
    dspMs: 0
  };
  var ui = {
    preset: 0, a4: 440, lockedStr: -1, meterMode: 0, dark: true, refSound: true
  };
  var tunedStrings = {};
  var strobePhase = 0;
  var needleVisual = 0;
  var lockPulse = 0;

  // Audio state
  var audioCtx = null;
  var micStream = null;
  var analyser = null;
  var micSource = null;
  var wakeLock = null;
  var mode = 'idle'; // 'idle' | 'mic' | 'demo'
  var demoStartMs = 0;
  var demoStringCursor = 0;
  var demoPhase = 0;
  var rafId = 0;
  var wasmEx = null;
  var destroyed = false;

  // Reference tone synth (plucked acoustic string harmonic decay)
  function ensureAudioCtx(){
    if (!audioCtx){
      var Ctx = window.AudioContext || window.webkitAudioContext;
      if (Ctx) audioCtx = new Ctx();
    }
    if (audioCtx && audioCtx.state === 'suspended'){
      audioCtx.resume().catch(function(){});
    }
    return audioCtx;
  }

  function playPluckedRefTone(hz){
    if (!ui.refSound || !hz || hz < 30) return;
    try {
      var ctx = ensureAudioCtx();
      if (!ctx) return;
      var now = ctx.currentTime;
      var dur = 1.65;
      var master = ctx.createGain();
      master.gain.setValueAtTime(0.0001, now);
      master.gain.linearRampToValueAtTime(0.18, now + 0.012);
      master.gain.exponentialRampToValueAtTime(0.0008, now + dur);

      var filter = ctx.createBiquadFilter();
      filter.type = 'lowpass';
      filter.frequency.setValueAtTime(Math.min(hz * 7, 3600), now);
      filter.frequency.exponentialRampToValueAtTime(Math.max(hz * 2.1, 320), now + dur * 0.85);
      filter.Q.value = 1.2;

      master.connect(filter);
      filter.connect(ctx.destination);

      var amps = [1.0, 0.55, 0.28, 0.14, 0.06];
      for (var k = 0; k < amps.length; k++){
        var osc = ctx.createOscillator();
        var g = ctx.createGain();
        osc.type = k === 0 ? 'triangle' : 'sine';
        osc.frequency.setValueAtTime(hz * (k + 1), now);
        g.gain.setValueAtTime(amps[k] * 0.45, now);
        osc.connect(g);
        g.connect(master);
        osc.start(now);
        osc.stop(now + dur + 0.05);
      }
    } catch (_e) {}
  }

  function releaseWakeLock(){
    if (wakeLock){
      try { wakeLock.release(); } catch (_e) {}
      wakeLock = null;
    }
  }

  function requestWakeLock(){
    if (navigator.wakeLock && navigator.wakeLock.request){
      navigator.wakeLock.request('screen').then(function(wl){ wakeLock = wl; }).catch(function(){});
    }
  }

  function stopMic(){
    if (micSource){ try { micSource.disconnect(); } catch (_e) {} micSource = null; }
    if (micStream){
      micStream.getTracks().forEach(function(t){ try { t.stop(); } catch (_e) {} });
      micStream = null;
    }
    analyser = null;
    releaseWakeLock();
  }

  function setError(msg){
    var box = el.querySelector('[data-tuner-error]');
    if (!box) return;
    if (msg){
      box.textContent = msg;
      box.classList.remove('hidden');
    } else {
      box.textContent = '';
      box.classList.add('hidden');
    }
  }

  function updateActionButtons(){
    var micBtn = el.querySelector('[data-tuner-mic]');
    var micLabel = el.querySelector('[data-tuner-mic-label]');
    var micDot = el.querySelector('[data-tuner-mic-dot]');
    var demoBtn = el.querySelector('[data-tuner-demo]');
    var demoLabel = el.querySelector('[data-tuner-demo-label]');

    if (micBtn){
      var isMic = (mode === 'mic');
      micBtn.setAttribute('data-active', isMic ? '1' : '0');
      micBtn.setAttribute('aria-pressed', isMic ? 'true' : 'false');
      if (micLabel) micLabel.textContent = isMic ? 'Listening · Stop' : 'Enable Microphone';
      if (micDot) micDot.style.opacity = isMic ? '1' : '0';
    }
    if (demoBtn){
      var isDemo = (mode === 'demo');
      demoBtn.setAttribute('data-active', isDemo ? '1' : '0');
      demoBtn.setAttribute('aria-pressed', isDemo ? 'true' : 'false');
      if (demoLabel) demoLabel.textContent = isDemo ? 'Stop Demo Pluck' : 'Demo Pluck';
    }
  }

  function updateReadoutDOM(){
    var noteEl = el.querySelector('[data-tuner-note]');
    var octEl = el.querySelector('[data-tuner-oct]');
    var statusEl = el.querySelector('[data-tuner-status]');
    var hzEl = el.querySelector('[data-tuner-hz]');
    var targetEl = el.querySelector('[data-tuner-target]');
    var dspEl = el.querySelector('[data-tuner-dsp]');
    var levelFill = el.querySelector('[data-tuner-level]');
    var faceEl = el.querySelector('[data-tuner-face]');

    var active = latest.active === 1 && latest.noteIdx >= 0 && latest.noteIdx < 12;
    var locked = active && latest.locked === 1;
    var absCents = Math.abs(latest.cents);

    if (faceEl){
      var stateAttr = 'idle';
      if (active){
        if (locked || absCents <= 2.5) stateAttr = 'tuned';
        else if (absCents <= 12) stateAttr = 'close';
        else stateAttr = 'off';
      }
      faceEl.setAttribute('data-pitch-state', stateAttr);
    }

    if (active){
      if (noteEl) noteEl.textContent = NOTE_NAMES[latest.noteIdx];
      if (octEl) octEl.textContent = String(latest.octave);
      if (statusEl){
        if (locked){
          statusEl.textContent = 'IN TUNE';
        } else if (absCents <= 2.5){
          var c0 = (latest.cents >= 0 ? '+' : '') + latest.cents.toFixed(1) + '¢';
          statusEl.textContent = c0 + ' · HOLD';
        } else {
          var sign = latest.cents > 0 ? '+' : '−';
          var dir = latest.cents > 0 ? 'TUNE DOWN' : 'TUNE UP';
          statusEl.textContent = sign + absCents.toFixed(1) + '¢ · ' + dir;
        }
      }
      if (hzEl) hzEl.textContent = latest.freq.toFixed(2) + ' Hz';
      if (targetEl) targetEl.textContent = 'target ' + latest.targetHz.toFixed(2) + ' Hz';
      if (locked && latest.strIdx >= 0){
        var k = ui.preset + ':' + latest.strIdx;
        tunedStrings[k] = true;
      }
    } else {
      if (noteEl) noteEl.textContent = '--';
      if (octEl) octEl.textContent = '';
      if (statusEl){
        if (mode === 'mic') statusEl.textContent = 'LISTENING · PLUCK A STRING';
        else if (mode === 'demo') statusEl.textContent = 'DEMO PLUCK · ANALYZING';
        else statusEl.textContent = 'READY · ENABLE MIC OR DEMO';
      }
      if (hzEl) hzEl.textContent = '0.00 Hz';
      if (targetEl) targetEl.textContent = 'A4 = ' + ui.a4 + ' Hz';
    }

    if (dspEl){
      if (mode === 'idle'){
        dspEl.textContent = 'Julia WasmGC YIN';
      } else {
        dspEl.textContent = 'YIN ' + latest.dspMs.toFixed(2) + ' ms · ' + Math.round(sampleRate / 1000) + ' kHz';
      }
    }

    if (levelFill){
      var pct = mode === 'idle' ? 0 : Math.min(100, Math.round(Math.pow(latest.rms * 3.8, 0.72) * 100));
      levelFill.style.width = pct + '%';
    }

    // Highlight active detected string + tuned check dots on peg buttons
    var pegs = el.querySelectorAll('[data-string-peg]');
    for (var i = 0; i < pegs.length; i++){
      var idx = parseInt(pegs[i].getAttribute('data-string-peg'), 10);
      var isDetected = active && latest.strIdx === idx;
      var isTuned = !!tunedStrings[ui.preset + ':' + idx];
      pegs[i].setAttribute('data-detected', isDetected ? '1' : '0');
      pegs[i].setAttribute('data-tuned', isTuned ? '1' : '0');
    }
  }

  // Synthesize realistic harmonic guitar pluck sweeping smoothly from flat -> dead-on 0.0c
  function fillDemoPluckFrame(nowMs){
    sampleRate = 48000;
    var notes = PRESET_MIDI[ui.preset];
    if (!notes || notes.length === 0) notes = [40,45,50,55,59,64];
    var sIdx = ui.lockedStr >= 0 && ui.lockedStr < notes.length ? ui.lockedStr : (demoStringCursor % notes.length);
    var elapsed = (nowMs - demoStartMs) / 1000.0;

    // Cycle every 4.2s when in Auto mode
    if (ui.lockedStr < 0 && elapsed >= 4.2){
      demoStringCursor = (demoStringCursor + 1) % notes.length;
      demoStartMs = nowMs;
      elapsed = 0;
      sIdx = demoStringCursor;
    }
    var t = elapsed % 4.2;
    var targetHz = midiToHz(notes[sIdx], ui.a4);

    // Realistic tuning gesture: starts -14c flat, smoothly tunes up to 0.0c by t=1.6s, holds locked until t=3.8s
    var centsOffset = 0;
    if (t < 1.6){
      var u = t / 1.6;
      var ease = 1 - Math.pow(1 - u, 3);
      centsOffset = -14.0 * (1 - ease);
    } else if (t < 3.8){
      centsOffset = 0.0;
    } else {
      // Quiet gap between plucks
      pcm.fill(0);
      return;
    }

    var freq = targetHz * Math.pow(2, centsOffset / 1200.0);
    var env = t < 0.04 ? (t / 0.04) : Math.max(0.22, Math.exp(-(t - 0.04) * 0.42));
    var wStep = 2 * Math.PI * freq / sampleRate;
    var p = demoPhase;
    for (var i = 0; i < BUF_LEN; i++){
      var w = p + i * wStep;
      var s = 0.48 * Math.sin(w)
            + 0.34 * Math.sin(2 * w + 0.3)
            + 0.17 * Math.sin(3 * w + 0.7)
            + 0.09 * Math.sin(4 * w + 1.1)
            + 0.04 * Math.sin(5 * w + 1.8);
      pcm[i] = 0.36 * env * s;
    }
    demoPhase = (p + 800 * wStep) % (2 * Math.PI);
  }

  // HiDPI Canvas2D instrument renderer: Arc Needle (mode 0) & Peterson Strobe Ring (mode 1)
  function renderGauge(dtSec){
    var canvas = el.querySelector('canvas[data-tuner-canvas]');
    if (!canvas) return;
    var rect = canvas.getBoundingClientRect();
    var cssW = Math.max(280, Math.round(rect.width || 520));
    var cssH = Math.max(170, Math.round(rect.height || 220));
    var dpr = Math.min(window.devicePixelRatio || 1, 2.5);
    var targetW = Math.round(cssW * dpr);
    var targetH = Math.round(cssH * dpr);
    if (canvas.width !== targetW || canvas.height !== targetH){
      canvas.width = targetW;
      canvas.height = targetH;
    }
    var ctx = canvas.getContext('2d');
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, cssW, cssH);

    var dark = ui.dark;
    var active = latest.active === 1 && latest.noteIdx >= 0;
    var targetCents = active ? Math.max(-50, Math.min(50, latest.cents)) : 0;
    var smoothRate = Math.min(1, dtSec * 14);
    needleVisual += (targetCents - needleVisual) * smoothRate;

    var absC = Math.abs(needleVisual);
    var isLocked = active && (latest.locked === 1 || absC <= 2.5);
    lockPulse += ((isLocked ? 1 : 0) - lockPulse) * Math.min(1, dtSec * 10);

    var colTrack   = dark ? 'rgba(255,255,255,0.09)' : 'rgba(20,22,27,0.10)';
    var colTick    = dark ? 'rgba(255,255,255,0.22)' : 'rgba(20,22,27,0.24)';
    var colTickMaj = dark ? 'rgba(255,255,255,0.52)' : 'rgba(20,22,27,0.55)';
    var colMuted   = dark ? 'rgba(154,164,180,0.72)' : 'rgba(92,98,112,0.82)';
    var colGreen   = dark ? '#22C55E' : '#16A34A';
    var colAmber   = dark ? '#F59E0B' : '#D97706';
    var colCoral   = dark ? '#F43F5E' : '#E11D48';
    var colIdle    = dark ? 'rgba(244,244,241,0.34)' : 'rgba(20,22,27,0.28)';

    var accent = colIdle;
    if (active){
      if (absC <= 2.5) accent = colGreen;
      else if (absC <= 12) accent = colAmber;
      else accent = colCoral;
    }

    if (ui.meterMode === 1){
      // === STROBE RING MODE (Peterson-style dual concentric wheel) ===
      var cx = cssW * 0.5;
      var cy = cssH * 0.56;
      var outerR = Math.min(cssW * 0.34, cssH * 0.39);
      var innerR = outerR * 0.68;

      if (active){
        // Angular velocity proportional to cents error; freezes dead still at 0 cents!
        strobePhase += needleVisual * 0.14 * dtSec;
      }

      // Ambient lock bloom behind ring
      if (lockPulse > 0.02){
        var grad = ctx.createRadialGradient(cx, cy, innerR * 0.4, cx, cy, outerR * 1.25);
        grad.addColorStop(0, dark ? 'rgba(34,197,94,' + (0.16 * lockPulse).toFixed(3) + ')' : 'rgba(22,163,74,' + (0.14 * lockPulse).toFixed(3) + ')');
        grad.addColorStop(1, 'rgba(34,197,94,0)');
        ctx.fillStyle = grad;
        ctx.beginPath();
        ctx.arc(cx, cy, outerR * 1.25, 0, Math.PI * 2);
        ctx.fill();
      }

      // Outer 24-segment fine strobe ring
      var segsOuter = 24;
      var stepO = (Math.PI * 2) / segsOuter;
      ctx.lineWidth = Math.max(8, outerR * 0.16);
      ctx.lineCap = 'butt';
      for (var i = 0; i < segsOuter; i++){
        var a0 = strobePhase + i * stepO;
        var a1 = a0 + stepO * 0.46;
        ctx.beginPath();
        ctx.arc(cx, cy, outerR, a0, a1);
        ctx.strokeStyle = active ? accent : colTrack;
        ctx.globalAlpha = active ? 0.88 : 0.7;
        ctx.stroke();
      }

      // Inner 12-segment coarse strobe ring (half speed)
      var segsInner = 12;
      var stepI = (Math.PI * 2) / segsInner;
      ctx.lineWidth = Math.max(5, outerR * 0.10);
      for (var j = 0; j < segsInner; j++){
        var b0 = strobePhase * 0.5 + j * stepI;
        var b1 = b0 + stepI * 0.44;
        ctx.beginPath();
        ctx.arc(cx, cy, innerR, b0, b1);
        ctx.strokeStyle = active ? accent : colTrack;
        ctx.globalAlpha = active ? 0.46 : 0.45;
        ctx.stroke();
      }
      ctx.globalAlpha = 1;

      // Top 12-o'clock reference reticle
      ctx.beginPath();
      ctx.moveTo(cx, cy - outerR - 16);
      ctx.lineTo(cx - 5, cy - outerR - 24);
      ctx.lineTo(cx + 5, cy - outerR - 24);
      ctx.closePath();
      ctx.fillStyle = isLocked ? colGreen : colTickMaj;
      ctx.fill();

      // Center precision hairline circle + label
      ctx.beginPath();
      ctx.arc(cx, cy, innerR * 0.62, 0, Math.PI * 2);
      ctx.strokeStyle = colTrack;
      ctx.lineWidth = 1;
      ctx.stroke();

      ctx.font = '600 11px "JetBrains Mono", ui-monospace, monospace';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = active ? accent : colMuted;
      ctx.fillText(active ? (isLocked ? 'LOCKED' : (needleVisual > 0 ? 'CW · SHARP' : 'CCW · FLAT')) : 'STROBE', cx, cy);

      // Left / Right directional etchings
      ctx.font = '500 11px "Inter", system-ui, sans-serif';
      ctx.fillStyle = colMuted;
      ctx.textAlign = 'right';
      ctx.fillText('♭ FLAT', cx - outerR - 18, cy);
      ctx.textAlign = 'left';
      ctx.fillText('SHARP ♯', cx + outerR + 18, cy);

      ctx.restore();
      return;
    }

    // === ARC NEEDLE MODE (120-degree precision analog studio meter) ===
    var acx = cssW * 0.5;
    var acy = cssH * 0.94;
    var radius = Math.min(cssW * 0.43, cssH * 0.78);
    var spanRad = (116 * Math.PI) / 180; // -58 deg to +58 deg around -90 deg (top)
    var startAngle = -Math.PI * 0.5 - spanRad * 0.5;
    var endAngle = -Math.PI * 0.5 + spanRad * 0.5;

    function centsToAngle(c){
      return -Math.PI * 0.5 + (c / 50.0) * (spanRad * 0.5);
    }

    // Subtle emerald glow at 12-o'clock sweet spot when locked
    if (lockPulse > 0.02){
      var sx = acx;
      var sy = acy - radius;
      var gGlow = ctx.createRadialGradient(sx, sy, 2, sx, sy, 46);
      gGlow.addColorStop(0, dark ? 'rgba(34,197,94,' + (0.36 * lockPulse).toFixed(3) + ')' : 'rgba(22,163,74,' + (0.28 * lockPulse).toFixed(3) + ')');
      gGlow.addColorStop(1, 'rgba(34,197,94,0)');
      ctx.fillStyle = gGlow;
      ctx.beginPath();
      ctx.arc(sx, sy, 46, 0, Math.PI * 2);
      ctx.fill();
    }

    // Base hairline arc
    ctx.beginPath();
    ctx.arc(acx, acy, radius, startAngle, endAngle);
    ctx.strokeStyle = colTrack;
    ctx.lineWidth = 2;
    ctx.stroke();

    // Sweet-spot emerald arc band (-2.5c .. +2.5c)
    ctx.beginPath();
    ctx.arc(acx, acy, radius, centsToAngle(-2.8), centsToAngle(2.8));
    ctx.strokeStyle = colGreen;
    ctx.globalAlpha = isLocked ? 1.0 : 0.45;
    ctx.lineWidth = isLocked ? 5 : 3.5;
    ctx.lineCap = 'round';
    ctx.stroke();
    ctx.globalAlpha = 1;

    // Fine tick marks every 2 cents, medium every 10 cents, major at -50, 0, +50
    for (var c = -50; c <= 50; c += 2){
      var ang = centsToAngle(c);
      var isCenter = (c === 0);
      var isMajor = (c % 10 === 0);
      var len = isCenter ? 18 : (isMajor ? 13 : 6);
      var rOut = radius + (isCenter ? 4 : 0);
      var rIn = rOut - len;
      ctx.beginPath();
      ctx.moveTo(acx + Math.cos(ang) * rIn, acy + Math.sin(ang) * rIn);
      ctx.lineTo(acx + Math.cos(ang) * rOut, acy + Math.sin(ang) * rOut);
      ctx.lineWidth = isCenter ? 2.4 : (isMajor ? 1.6 : 1);
      ctx.strokeStyle = isCenter ? (isLocked ? colGreen : colTickMaj) : (isMajor ? colTickMaj : colTick);
      ctx.stroke();
    }

    // Scale numerals (-50, -20, 0, +20, +50)
    ctx.font = '500 10px "JetBrains Mono", ui-monospace, monospace';
    ctx.fillStyle = colMuted;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    var labels = [-50, -30, -10, 0, 10, 30, 50];
    for (var li = 0; li < labels.length; li++){
      var lc = labels[li];
      var la = centsToAngle(lc);
      var lr = radius + 16;
      var txt = lc === 0 ? '0' : (lc > 0 ? '+' + lc : String(lc));
      ctx.fillStyle = lc === 0 && isLocked ? colGreen : colMuted;
      ctx.fillText(txt, acx + Math.cos(la) * lr, acy + Math.sin(la) * lr);
    }

    // Hardware flat / sharp etchings
    ctx.font = '600 11px "Inter", system-ui, sans-serif';
    ctx.fillStyle = colMuted;
    ctx.textAlign = 'left';
    ctx.fillText('♭ FLAT', acx - radius * 0.94, acy - 16);
    ctx.textAlign = 'right';
    ctx.fillText('SHARP ♯', acx + radius * 0.94, acy - 16);

    // Tapered damped needle
    var nAng = centsToAngle(needleVisual);
    var tipR = radius - 6;
    var tailR = 14;
    var cosA = Math.cos(nAng), sinA = Math.sin(nAng);
    var perpX = -sinA, perpY = cosA;

    ctx.save();
    if (active){
      ctx.shadowColor = accent;
      ctx.shadowBlur = isLocked ? 14 : 7;
    }
    ctx.beginPath();
    ctx.moveTo(acx + cosA * tipR, acy + sinA * tipR);
    ctx.lineTo(acx - cosA * tailR + perpX * 2.4, acy - sinA * tailR + perpY * 2.4);
    ctx.lineTo(acx - cosA * tailR - perpX * 2.4, acy - sinA * tailR - perpY * 2.4);
    ctx.closePath();
    ctx.fillStyle = accent;
    ctx.fill();
    ctx.restore();

    // Machined pivot cap
    ctx.beginPath();
    ctx.arc(acx, acy, 6.5, 0, Math.PI * 2);
    ctx.fillStyle = dark ? '#1E232D' : '#E7E4DC';
    ctx.fill();
    ctx.lineWidth = 2;
    ctx.strokeStyle = active ? accent : colTickMaj;
    ctx.stroke();

    ctx.restore();
  }

  var lastFrameMs = 0;
  function frame(nowMs){
    if (destroyed) return;
    rafId = window.requestAnimationFrame(frame);
    var dtSec = lastFrameMs ? Math.min(0.05, (nowMs - lastFrameMs) / 1000) : 0.016;
    lastFrameMs = nowMs;

    if (wasmEx && typeof wasmEx.tuner_tick === 'function'){
      if (mode === 'mic' && analyser){
        analyser.getFloatTimeDomainData(pcm);
        var t0 = performance.now();
        wasmEx.tuner_tick();
        latest.dspMs = performance.now() - t0;
        updateReadoutDOM();
      } else if (mode === 'demo'){
        fillDemoPluckFrame(nowMs);
        var d0 = performance.now();
        wasmEx.tuner_tick();
        latest.dspMs = performance.now() - d0;
        updateReadoutDOM();
      }
    }
    renderGauge(dtSec);
  }

  function startMic(){
    setError('');
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia){
      setError('Microphone access requires HTTPS and a browser supporting getUserMedia.');
      return;
    }
    var ctx = ensureAudioCtx();
    if (!ctx){
      setError('Web Audio API is unavailable in this browser.');
      return;
    }
    navigator.mediaDevices.getUserMedia({
      audio: {
        echoCancellation: false,
        noiseSuppression: false,
        autoGainControl: false
      },
      video: false
    }).then(function(stream){
      if (destroyed){
        stream.getTracks().forEach(function(t){ t.stop(); });
        return;
      }
      stopMic();
      micStream = stream;
      sampleRate = ctx.sampleRate || 48000;
      analyser = ctx.createAnalyser();
      analyser.fftSize = BUF_LEN;
      analyser.smoothingTimeConstant = 0;
      micSource = ctx.createMediaStreamSource(stream);
      micSource.connect(analyser);
      mode = 'mic';
      if (wasmEx && wasmEx.tuner_reset) wasmEx.tuner_reset();
      requestWakeLock();
      updateActionButtons();
      updateReadoutDOM();
    }).catch(function(err){
      var msg = (err && err.name === 'NotAllowedError')
        ? 'Microphone permission was denied. Allow microphone access in your browser bar and try again.'
        : 'Could not open microphone: ' + ((err && err.message) || String(err));
      setError(msg);
      mode = 'idle';
      updateActionButtons();
    });
  }

  function stopAll(){
    stopMic();
    mode = 'idle';
    latest.active = 0;
    latest.locked = 0;
    latest.rms = 0;
    if (wasmEx && wasmEx.tuner_reset) wasmEx.tuner_reset();
    updateActionButtons();
    updateReadoutDOM();
  }

  function toggleMic(){
    if (mode === 'mic'){ stopAll(); }
    else { startMic(); }
  }

  function toggleDemo(){
    setError('');
    if (mode === 'demo'){
      stopAll();
    } else {
      stopMic();
      mode = 'demo';
      demoStartMs = performance.now();
      demoPhase = 0;
      if (wasmEx && wasmEx.tuner_reset) wasmEx.tuner_reset();
      updateActionButtons();
      updateReadoutDOM();
    }
  }

  function applySync(p, a, s, m, d, r, playRefIfStringChanged){
    p = Number(p) || 0;
    a = Number(a) || 440;
    s = Number(s);
    if (isNaN(s)) s = -1;
    m = Number(m) || 0;
    var dark = Number(d) !== 0;
    var refOn = Number(r) !== 0;

    var prevP = ui.preset;
    var prevS = ui.lockedStr;
    ui.preset = p;
    ui.a4 = a;
    ui.lockedStr = s;
    ui.meterMode = m;
    ui.dark = dark;
    ui.refSound = refOn;

    document.documentElement.setAttribute('data-theme', dark ? 'dark' : 'light');

    if (wasmEx){
      if (prevP !== ui.preset && wasmEx.tuner_set_preset) wasmEx.tuner_set_preset(ui.preset);
      if (wasmEx.tuner_set_a4) wasmEx.tuner_set_a4(ui.a4);
      if (wasmEx.tuner_set_string) wasmEx.tuner_set_string(ui.lockedStr);
    }
    if (playRefIfStringChanged && ui.lockedStr >= 0 && ui.lockedStr !== prevS){
      var notes = PRESET_MIDI[ui.preset] || [];
      if (ui.lockedStr < notes.length){
        playPluckedRefTone(midiToHz(notes[ui.lockedStr], ui.a4));
      }
      if (mode === 'demo'){
        demoStartMs = performance.now();
      }
    }
    updateReadoutDOM();
  }

  var hasMounted = false;
  window.__tunerSync = function(p, a, s, m, d, r){
    applySync(p, a, s, m, d, r, hasMounted);
  };

  io._tunerMount = function(ex){
    wasmEx = ex;
    if (wasmEx.tuner_set_preset) wasmEx.tuner_set_preset(ui.preset);
    if (wasmEx.tuner_set_a4) wasmEx.tuner_set_a4(ui.a4);
    if (wasmEx.tuner_set_string) wasmEx.tuner_set_string(ui.lockedStr);
    hasMounted = true;

    var micBtn = el.querySelector('[data-tuner-mic]');
    var demoBtn = el.querySelector('[data-tuner-demo]');
    var onMic = function(ev){ ev.preventDefault(); toggleMic(); };
    var onDemo = function(ev){ ev.preventDefault(); toggleDemo(); };
    if (micBtn) micBtn.addEventListener('click', onMic);
    if (demoBtn) demoBtn.addEventListener('click', onDemo);

    // Keyboard shortcuts: Space toggles mic, D toggles demo pluck
    var onKey = function(ev){
      if (ev.target && (ev.target.tagName === 'INPUT' || ev.target.tagName === 'SELECT' || ev.target.tagName === 'TEXTAREA')) return;
      if (ev.code === 'Space'){ ev.preventDefault(); toggleMic(); }
      else if (ev.key === 'd' || ev.key === 'D'){ toggleDemo(); }
    };
    window.addEventListener('keydown', onKey);

    updateActionButtons();
    updateReadoutDOM();
    rafId = window.requestAnimationFrame(frame);

    return function cleanup(){
      destroyed = true;
      if (rafId) window.cancelAnimationFrame(rafId);
      if (window.__tunerSync) delete window.__tunerSync;
      if (micBtn) micBtn.removeEventListener('click', onMic);
      if (demoBtn) demoBtn.removeEventListener('click', onDemo);
      window.removeEventListener('keydown', onKey);
      stopMic();
      if (audioCtx){ try { audioCtx.close(); } catch (_e) {} audioCtx = null; }
    };
  };

  return {
    tuner_audio: {
      sample: function(i){ return pcm[i] || 0.0; },
      buf_len: function(){ return BUF_LEN; },
      sample_rate: function(){ return sampleRate; },
      publish: function(active, freq, cents, targetHz, rms, clarity, noteIdx, octave, strIdx, locked){
        latest.active = active;
        latest.freq = freq;
        latest.cents = cents;
        latest.targetHz = targetHz;
        latest.rms = rms;
        latest.clarity = clarity;
        latest.noteIdx = noteIdx;
        latest.octave = octave;
        latest.strIdx = strIdx;
        latest.locked = locked;
      }
    }
  };
};
})();
"""
end

function _tuner_hydrate_js(_analysis, _sig_idx, component_name)::Vector{String}
    if component_name != "GuitarTuner"
        return String[]
    end
    return String[
        "if(_io&&typeof _io._tunerMount==='function'){island._therapyUnsubs.push(_io._tunerMount(ex));}",
    ]
end

function register_tuner_host_extension!()
    Therapy.register_host_extension!(Therapy.HostExtension(
        name = "TunerAudio",
        host_modules = ["tuner_audio"],
        runtime_js = _tuner_runtime_js,
        phase2_exprs = _tuner_phase2_exprs,
        hydrate_js = _tuner_hydrate_js,
    ))
end
