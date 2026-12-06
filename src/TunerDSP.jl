# TunerDSP.jl - Pure-Julia YIN Pitch Detection & Guitar Tuning Engine (WasmGC-safe)
#
# Zero-allocation per-frame DSP designed for WasmTarget.jl strict static subset:
#   1. RMS amplitude + noise gate
#   2. YIN difference function d(tau) over [tau_min, tau_max]
#   3. Cumulative Mean Normalized Difference Function (CMNDF)
#   4. Absolute threshold search (0.14) with local minimum refinement (prevents octave errors)
#   5. Parabolic sub-sample lag interpolation (sub-0.3-cent accuracy at 44.1/48 kHz)
#   6. Exact MIDI/Hz/Cents mapping across 8 presets + A4 calibration (432..448 Hz)
#   7. Attack-transient rejection, exponential needle smoothing, hold-decay, and in-tune lock

const TUNER_BUF_LEN = 4096
const TUNER_HALF_LEN = 1600

# Tuning presets encoded as MIDI note numbers (6 strings low-to-high; -1 = unused slot).
# Preset IDs:
#   0 = Standard       (E2 A2 D3 G3 B3 E4)
#   1 = Drop D         (D2 A2 D3 G3 B3 E4)
#   2 = Half-Step Down (Eb2 Ab2 Db3 Gb3 Bb3 Eb4)
#   3 = Open G         (D2 G2 D3 G3 B3 D4)
#   4 = DADGAD         (D2 A2 D3 G3 A3 D4)
#   5 = Open D         (D2 A2 D3 F#3 A3 D4)
#   6 = Bass 4-String  (E1 A1 D2 G2)
#   7 = Chromatic      (all 12 semitones)
const PRESET_COUNT = Int32(8)

@inline function preset_string_count(preset::Int32)::Int32
    if preset == Int32(6)
        return Int32(4)
    elseif preset == Int32(7)
        return Int32(0)
    else
        return Int32(6)
    end
end

@inline function preset_string_midi(preset::Int32, idx::Int32)::Int32
    # idx is 0-based (0..5)
    if preset == Int32(0) # Standard: E2 A2 D3 G3 B3 E4
        idx == Int32(0) && return Int32(40)
        idx == Int32(1) && return Int32(45)
        idx == Int32(2) && return Int32(50)
        idx == Int32(3) && return Int32(55)
        idx == Int32(4) && return Int32(59)
        idx == Int32(5) && return Int32(64)
    elseif preset == Int32(1) # Drop D: D2 A2 D3 G3 B3 E4
        idx == Int32(0) && return Int32(38)
        idx == Int32(1) && return Int32(45)
        idx == Int32(2) && return Int32(50)
        idx == Int32(3) && return Int32(55)
        idx == Int32(4) && return Int32(59)
        idx == Int32(5) && return Int32(64)
    elseif preset == Int32(2) # Eb Half-Step Down: Eb2 Ab2 Db3 Gb3 Bb3 Eb4
        idx == Int32(0) && return Int32(39)
        idx == Int32(1) && return Int32(44)
        idx == Int32(2) && return Int32(49)
        idx == Int32(3) && return Int32(54)
        idx == Int32(4) && return Int32(58)
        idx == Int32(5) && return Int32(63)
    elseif preset == Int32(3) # Open G: D2 G2 D3 G3 B3 D4
        idx == Int32(0) && return Int32(38)
        idx == Int32(1) && return Int32(43)
        idx == Int32(2) && return Int32(50)
        idx == Int32(3) && return Int32(55)
        idx == Int32(4) && return Int32(59)
        idx == Int32(5) && return Int32(62)
    elseif preset == Int32(4) # DADGAD: D2 A2 D3 G3 A3 D4
        idx == Int32(0) && return Int32(38)
        idx == Int32(1) && return Int32(45)
        idx == Int32(2) && return Int32(50)
        idx == Int32(3) && return Int32(55)
        idx == Int32(4) && return Int32(57)
        idx == Int32(5) && return Int32(62)
    elseif preset == Int32(5) # Open D: D2 A2 D3 F#3 A3 D4
        idx == Int32(0) && return Int32(38)
        idx == Int32(1) && return Int32(45)
        idx == Int32(2) && return Int32(50)
        idx == Int32(3) && return Int32(54)
        idx == Int32(4) && return Int32(57)
        idx == Int32(5) && return Int32(62)
    elseif preset == Int32(6) # Bass 4-String: E1 A1 D2 G2
        idx == Int32(0) && return Int32(28)
        idx == Int32(1) && return Int32(33)
        idx == Int32(2) && return Int32(38)
        idx == Int32(3) && return Int32(43)
    end
    return Int32(-1)
end

@inline function midi_to_hz(midi::Float64, a4_hz::Float64)::Float64
    return a4_hz * (2.0 ^ ((midi - 69.0) / 12.0))
end

@inline function hz_to_midi(freq::Float64, a4_hz::Float64)::Float64
    return 69.0 + 12.0 * log2(freq / a4_hz)
end

@inline function cents_between(freq::Float64, target_hz::Float64)::Float64
    return 1200.0 * log2(freq / target_hz)
end

mutable struct TunerEngineState
    pcm::Vector{Float64}
    diff::Vector{Float64}
    cmndf::Vector{Float64}
    preset::Int32
    a4_hz::Float64
    locked_string::Int32     # -1 = Auto, 0..5 = manual string index
    meter_mode::Int32        # 0 = Arc Needle, 1 = Strobe Ring
    smooth_freq::Float64
    smooth_cents::Float64
    smooth_rms::Float64
    last_clarity::Float64
    last_note_idx::Int32     # 0..11 (C=0, C#=1, ..., B=11), -1 = none
    last_octave::Int32
    last_string_idx::Int32   # 0..5 or -1
    last_target_hz::Float64
    hold_frames::Int32
    lock_frames::Int32
    prev_rms::Float64
    attack_skip::Int32
end

function create_empty_tuner_state()::TunerEngineState
    return TunerEngineState(
        Float64[],
        Float64[],
        Float64[],
        Int32(0),
        440.0,
        Int32(-1),
        Int32(0),
        0.0,
        0.0,
        0.0,
        0.0,
        Int32(-1),
        Int32(0),
        Int32(-1),
        0.0,
        Int32(0),
        Int32(0),
        0.0,
        Int32(0),
    )
end

function ensure_tuner_buffers!(st::TunerEngineState)::Nothing
    if length(st.pcm) < TUNER_BUF_LEN
        st.pcm = zeros(Float64, TUNER_BUF_LEN)
    end
    if length(st.diff) < TUNER_HALF_LEN + 1
        st.diff = zeros(Float64, TUNER_HALF_LEN + 1)
    end
    if length(st.cmndf) < TUNER_HALF_LEN + 1
        st.cmndf = zeros(Float64, TUNER_HALF_LEN + 1)
    end
    return nothing
end

function create_tuner_state()::TunerEngineState
    st = create_empty_tuner_state()
    ensure_tuner_buffers!(st)
    return st
end

"""
    yin_detect_pitch!(pcm, diff, cmndf, n, sample_rate; min_hz=36.0, max_hz=1200.0, threshold=0.14)
        -> Tuple{Float64, Float64, Float64}

Pure-Julia YIN fundamental frequency estimator returning `(freq_hz, clarity, rms)`.
Returns `(0.0, 0.0, rms)` when the signal is below the noise gate or unpitched.
"""
function yin_detect_pitch!(
    pcm::Vector{Float64},
    diff::Vector{Float64},
    cmndf::Vector{Float64},
    n::Int32,
    sample_rate::Float64;
    min_hz::Float64 = 36.0,
    max_hz::Float64 = 1200.0,
    threshold::Float64 = 0.14,
    rms_gate::Float64 = 0.008,
)::Tuple{Float64, Float64, Float64}
    # 1. Remove DC offset and compute RMS energy
    mean_val = 0.0
    i = Int32(1)
    while i <= n
        @inbounds mean_val += pcm[i]
        i += Int32(1)
    end
    inv_n = 1.0 / Float64(n)
    mean_val *= inv_n

    sum_sq = 0.0
    i = Int32(1)
    while i <= n
        @inbounds v = pcm[i] - mean_val
        @inbounds pcm[i] = v
        sum_sq += v * v
        i += Int32(1)
    end
    rms = sqrt(sum_sq * inv_n)
    if rms < rms_gate
        return (0.0, 0.0, rms)
    end

    # 2. Lag search bounds for guitar + 4-string bass range (35 Hz..1200 Hz)
    max_lag = n - Int32(1024)
    if max_lag > Int32(TUNER_HALF_LEN)
        max_lag = Int32(TUNER_HALF_LEN)
    end
    tau_min = Int32(floor(sample_rate / max_hz))
    tau_max = Int32(ceil(sample_rate / min_hz))
    if tau_min < Int32(2)
        tau_min = Int32(2)
    end
    if tau_max > max_lag
        tau_max = max_lag
    end
    if tau_max <= tau_min + Int32(2)
        return (0.0, 0.0, rms)
    end

    # 3. YIN difference function + Cumulative Mean Normalized Difference Function
    # Using correlation window w_len = 1536 covers >1.3 full cycles even for Bass E1
    # (41.2 Hz at 48 kHz) while staying sub-millisecond in compiled WasmGC.
    w_len = Int32(1536)
    if w_len > n - tau_max
        w_len = n - tau_max
    end

    @inbounds diff[1] = 0.0
    @inbounds cmndf[1] = 1.0
    running_sum = 0.0
    tau = Int32(1)
    while tau <= tau_max
        diff_sum = 0.0
        j = Int32(1)
        while j <= w_len
            @inbounds delta = pcm[j] - pcm[j + tau]
            diff_sum += delta * delta
            j += Int32(1)
        end
        @inbounds diff[tau + Int32(1)] = diff_sum
        running_sum += diff_sum
        if running_sum > 1e-18
            @inbounds cmndf[tau + Int32(1)] = diff_sum * Float64(tau) / running_sum
        else
            @inbounds cmndf[tau + Int32(1)] = 1.0
        end
        tau += Int32(1)
    end

    # 4. Absolute threshold search: find the FIRST dip below `threshold` and scan
    #    the entire contiguous valley below `threshold` for its true minimum.
    #    Scanning the whole valley prevents room-noise micro-bumps from stopping early
    #    on wide low-string valleys (E2, D2, Bass E1).
    best_tau = Int32(-1)
    tau = tau_min
    while tau <= tau_max
        @inbounds val = cmndf[tau + Int32(1)]
        if val < threshold
            min_val = val
            min_tau = tau
            tau += Int32(1)
            while tau <= tau_max
                @inbounds v = cmndf[tau + Int32(1)]
                if v < min_val
                    min_val = v
                    min_tau = tau
                elseif v >= threshold
                    break
                end
                tau += Int32(1)
            end
            best_tau = min_tau
            break
        end
        tau += Int32(1)
    end

    # Fallback: if no dip crossed strict threshold, check if there is a clean global
    # minimum below 0.28 (helps very quiet decaying tail notes stay tracked).
    if best_tau < Int32(0)
        gmin = 1.0
        gtau = Int32(-1)
        tau = tau_min
        while tau <= tau_max
            @inbounds val = cmndf[tau + Int32(1)]
            if val < gmin
                gmin = val
                gtau = tau
            end
            tau += Int32(1)
        end
        if gmin < 0.28 && gtau >= tau_min
            best_tau = gtau
        else
            return (0.0, 0.0, rms)
        end
    end

    @inbounds min_cmndf = cmndf[best_tau + Int32(1)]
    clarity = 1.0 - min_cmndf
    if clarity < 0.0
        clarity = 0.0
    end

    # 5. Parabolic interpolation on raw difference function d(tau) (YIN Sec. II.E)
    #    Interpolating d(tau) instead of cmndf(tau) eliminates cumulative-sum tilt.
    better_tau = Float64(best_tau)
    if best_tau > Int32(1) && best_tau < tau_max
        @inbounds s0 = diff[best_tau]
        @inbounds s1 = diff[best_tau + Int32(1)]
        @inbounds s2 = diff[best_tau + Int32(2)]
        denom = 2.0 * (s0 - 2.0 * s1 + s2)
        if denom > 1e-12
            shift = (s0 - s2) / denom
            if shift > -0.5 && shift < 0.5
                better_tau += shift
            end
        end
    end

    freq_hz = sample_rate / better_tau
    if freq_hz < min_hz || freq_hz > max_hz
        return (0.0, 0.0, rms)
    end
    return (freq_hz, clarity, rms)
end

"""
    match_target_note(freq_hz, a4_hz, preset, locked_string)
        -> Tuple{Int32, Int32, Int32, Float64, Float64}

Map a detected pitch `freq_hz` to `(note_idx, octave, string_idx, target_hz, cents)`.
In Chromatic mode (`preset == 7`), snaps to the nearest semitone across all octaves.
In Guitar/Bass presets, locks to `locked_string` if `>= 0`, otherwise auto-selects
the closest string in semitone distance.
"""
function match_target_note(
    freq_hz::Float64,
    a4_hz::Float64,
    preset::Int32,
    locked_string::Int32,
)::Tuple{Int32, Int32, Int32, Float64, Float64}
    detected_midi = hz_to_midi(freq_hz, a4_hz)
    n_strings = preset_string_count(preset)

    target_midi = Int32(round(detected_midi))
    chosen_str = Int32(-1)

    if n_strings > Int32(0)
        if locked_string >= Int32(0) && locked_string < n_strings
            chosen_str = locked_string
            target_midi = preset_string_midi(preset, locked_string)
        else
            best_dist = 1e9
            best_idx = Int32(0)
            best_m = preset_string_midi(preset, Int32(0))
            s = Int32(0)
            while s < n_strings
                m = preset_string_midi(preset, s)
                d = abs(detected_midi - Float64(m))
                if d < best_dist
                    best_dist = d
                    best_idx = s
                    best_m = m
                end
                s += Int32(1)
            end
            # If the plucked note is within +-5 semitones of a string, snap to that string;
            # otherwise fall back to chromatic nearest semitone so high frets still tune accurately!
            if best_dist <= 5.0
                chosen_str = best_idx
                target_midi = best_m
            else
                chosen_str = Int32(-1)
                target_midi = Int32(round(detected_midi))
            end
        end
    end

    target_hz = midi_to_hz(Float64(target_midi), a4_hz)
    cents = cents_between(freq_hz, target_hz)

    # MIDI 69 = A4 => C-1 = 0, C4 = 60 => octave = floor(midi/12) - 1, note = mod(midi, 12)
    note_idx = Int32(mod(target_midi, Int32(12)))
    octave = Int32(fld(target_midi, Int32(12)) - Int32(1))
    return (note_idx, octave, chosen_str, target_hz, cents)
end

"""
    update_tuner_state!(st::TunerEngineState, n::Int32, sample_rate::Float64) -> Int32

Run one full frame of pitch detection, attack-transient suppression, smoothing,
hold-decay, and in-tune lock tracking on `st.pcm[1:n]`. Returns `1` if an active
(or held) pitch readout is present, `0` when idle/silent.
"""
function update_tuner_state!(
    st::TunerEngineState,
    n::Int32,
    sample_rate::Float64,
)::Int32
    min_hz = st.preset == Int32(6) ? 35.0 : 58.0
    freq_hz, clarity, rms = yin_detect_pitch!(st.pcm, st.diff, st.cmndf, n, sample_rate; min_hz = min_hz)

    # Smooth RMS meter gently
    st.smooth_rms = 0.35 * rms + 0.65 * st.smooth_rms

    # Detect sharp pluck attack transient (sudden >2.4x energy spike): skip 2 frames (~33 ms)
    # so the initial sharp string attack doesn't flick the needle wildly sharp.
    if rms > 0.025 && st.prev_rms > 0.0 && rms > 2.4 * st.prev_rms
        st.attack_skip = Int32(2)
    end
    st.prev_rms = rms

    if st.attack_skip > Int32(0)
        st.attack_skip -= Int32(1)
        return st.hold_frames > Int32(0) ? Int32(1) : Int32(0)
    end

    if freq_hz > 0.0 && clarity >= 0.72
        note_idx, octave, str_idx, target_hz, raw_cents =
            match_target_note(freq_hz, st.a4_hz, st.preset, st.locked_string)

        # Clamp visual cents to [-50, +50] while preserving exact frequency readout
        clamped_cents = raw_cents
        if clamped_cents > 50.0
            clamped_cents = 50.0
        elseif clamped_cents < -50.0
            clamped_cents = -50.0
        end

        same_target = (note_idx == st.last_note_idx) && (octave == st.last_octave) && (st.hold_frames > Int32(0))
        if same_target
            # Smooth needle motion: faster when far away, silky steady near 0 cents
            alpha = abs(clamped_cents - st.smooth_cents) > 12.0 ? 0.42 : 0.22
            st.smooth_cents = alpha * clamped_cents + (1.0 - alpha) * st.smooth_cents
            st.smooth_freq = alpha * freq_hz + (1.0 - alpha) * st.smooth_freq
        else
            st.smooth_cents = clamped_cents
            st.smooth_freq = freq_hz
            st.lock_frames = Int32(0)
        end

        st.last_clarity = clarity
        st.last_note_idx = note_idx
        st.last_octave = octave
        st.last_string_idx = str_idx
        st.last_target_hz = target_hz
        st.hold_frames = Int32(28) # Hold steady ~0.45s during string ring-out

        if abs(st.smooth_cents) <= 2.5
            if st.lock_frames < Int32(60)
                st.lock_frames += Int32(1)
            end
        else
            st.lock_frames = Int32(0)
        end
        return Int32(1)
    else
        if st.hold_frames > Int32(0)
            st.hold_frames -= Int32(1)
            if st.hold_frames == Int32(0)
                st.lock_frames = Int32(0)
            end
            return Int32(1)
        end
        st.lock_frames = Int32(0)
        return Int32(0)
    end
end
