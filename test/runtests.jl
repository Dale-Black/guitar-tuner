using Test
using Random

include(joinpath(@__DIR__, "..", "src", "TunerDSP.jl"))

function synth_guitar_wave(freq::Float64, sr::Float64, n::Int; noise::Float64 = 0.005, seed::Int = 42)
    rng = Xoshiro(seed)
    buf = zeros(Float64, n)
    # Realistic plucked guitar spectrum: fundamental + strong 2nd, 3rd, 4th, 5th harmonics + white noise
    for i in 1:n
        t = (i - 1) / sr
        w = 2.0 * pi * freq * t
        s = 0.45 * sin(w) +
            0.35 * sin(2.0 * w + 0.3) +
            0.18 * sin(3.0 * w + 0.7) +
            0.10 * sin(4.0 * w + 1.1) +
            0.05 * sin(5.0 * w + 1.9)
        buf[i] = 0.35 * s + noise * randn(rng)
    end
    return buf
end

@testset "GuitarTuner Pure-Julia YIN DSP" begin
    sr = 48000.0
    diff = zeros(Float64, TUNER_HALF_LEN + 1)
    cmndf = zeros(Float64, TUNER_HALF_LEN + 1)

    @testset "Standard 6 guitar strings (< 0.5 cents error with rich harmonics)" begin
        # E2, A2, D3, G3, B3, E4
        targets = [
            (Int32(0), 40, 82.406889, Int32(4), Int32(2)),
            (Int32(1), 45, 110.00000, Int32(9), Int32(2)),
            (Int32(2), 50, 146.83238, Int32(2), Int32(3)),
            (Int32(3), 55, 195.99772, Int32(7), Int32(3)),
            (Int32(4), 59, 246.94165, Int32(11), Int32(3)),
            (Int32(5), 64, 329.62756, Int32(4), Int32(4)),
        ]
        for (sidx, midi, hz, exp_note, exp_oct) in targets
            pcm = synth_guitar_wave(hz, sr, TUNER_BUF_LEN)
            f, clarity, rms = yin_detect_pitch!(pcm, diff, cmndf, Int32(TUNER_BUF_LEN), sr)
            @test f > 0.0
            @test clarity > 0.90
            @test rms > 0.05
            err_cents = abs(cents_between(f, hz))
            @test err_cents < 0.5

            note_idx, octave, matched_s, target_hz, cents = match_target_note(f, 440.0, Int32(0), Int32(-1))
            @test note_idx == exp_note
            @test octave == exp_oct
            @test matched_s == sidx
            @test abs(cents) < 0.5
        end
    end

    @testset "Detuned strings report exact cents offset (+12.4c, -18.7c)" begin
        for offset in (-18.7, -3.2, 0.0, 2.1, 12.4)
            hz = 110.0 * (2.0 ^ (offset / 1200.0))
            pcm = synth_guitar_wave(hz, sr, TUNER_BUF_LEN)
            f, clarity, _ = yin_detect_pitch!(pcm, diff, cmndf, Int32(TUNER_BUF_LEN), sr)
            @test clarity > 0.90
            _, _, sidx, _, cents = match_target_note(f, 440.0, Int32(0), Int32(-1))
            @test sidx == Int32(1)
            @test abs(cents - offset) < 0.5
        end
    end

    @testset "Drop D (D2 = 73.42 Hz) and 4-String Bass (E1 = 41.20 Hz)" begin
        # Drop D low string
        pcm_d2 = synth_guitar_wave(73.41619, sr, TUNER_BUF_LEN)
        f_d2, cl_d2, _ = yin_detect_pitch!(pcm_d2, diff, cmndf, Int32(TUNER_BUF_LEN), sr; min_hz = 58.0)
        @test cl_d2 > 0.85
        @test abs(cents_between(f_d2, 73.41619)) < 0.5
        n_d2, o_d2, s_d2, _, c_d2 = match_target_note(f_d2, 440.0, Int32(1), Int32(-1))
        @test (n_d2, o_d2, s_d2) == (Int32(2), Int32(2), Int32(0))
        @test abs(c_d2) < 0.5

        # 4-String Bass E1 = 41.203 Hz at 48 kHz!
        pcm_e1 = synth_guitar_wave(41.20344, sr, TUNER_BUF_LEN)
        f_e1, cl_e1, _ = yin_detect_pitch!(pcm_e1, diff, cmndf, Int32(TUNER_BUF_LEN), sr; min_hz = 35.0)
        @test cl_e1 > 0.85
        @test abs(cents_between(f_e1, 41.20344)) < 0.5
        n_e1, o_e1, s_e1, _, c_e1 = match_target_note(f_e1, 440.0, Int32(6), Int32(-1))
        @test (n_e1, o_e1, s_e1) == (Int32(4), Int32(1), Int32(0))
        @test abs(c_e1) < 0.5
    end

    @testset "Silence and noise rejection + state smoothing and in-tune lock" begin
        st = create_tuner_state()
        fill!(st.pcm, 0.0)
        @test update_tuner_state!(st, Int32(TUNER_BUF_LEN), sr) == Int32(0)

        # Feed 15 steady frames of A2 (110 Hz) => locks in tune!
        wave = synth_guitar_wave(110.0, sr, TUNER_BUF_LEN)
        for _ in 1:15
            copyto!(st.pcm, wave)
            @test update_tuner_state!(st, Int32(TUNER_BUF_LEN), sr) == Int32(1)
        end
        @test st.last_note_idx == Int32(9)
        @test st.last_octave == Int32(2)
        @test st.last_string_idx == Int32(1)
        @test abs(st.smooth_cents) < 0.5
        @test st.lock_frames >= Int32(10)
    end
end
