# GuitarTuner.jl - Main Studio Instrument @island component
#
# Reactive controls (preset menu, A4 calibration, Arc/Strobe meter mode,
# dark/light studio theme, string peg locking, reference tone audio) run
# in Therapy.jl WasmGC signals and memos. Live pitch detection runs in the
# same WasmGC module via TunerHostExt + TunerDSP.jl (pure-Julia YIN).

function _preset_title(p::Int64)::String
    p == 0 && return "Standard"
    p == 1 && return "Drop D"
    p == 2 && return "Half-Step Down"
    p == 3 && return "Open G"
    p == 4 && return "DADGAD"
    p == 5 && return "Open D"
    p == 6 && return "Bass 4-String"
    return "Chromatic"
end

function _preset_notes_short(p::Int64)::String
    p == 0 && return "E A D G B E"
    p == 1 && return "D A D G B E"
    p == 2 && return "E♭ A♭ D♭ G♭ B♭ E♭"
    p == 3 && return "D G D G B D"
    p == 4 && return "D A D G A D"
    p == 5 && return "D A D F♯ A D"
    p == 6 && return "E A D G"
    return "All 12 notes"
end

function _peg_note(p::Int64, idx::Int64)::String
    if p == 0
        idx == 0 && return "E2"
        idx == 1 && return "A2"
        idx == 2 && return "D3"
        idx == 3 && return "G3"
        idx == 4 && return "B3"
        return "E4"
    elseif p == 1
        idx == 0 && return "D2"
        idx == 1 && return "A2"
        idx == 2 && return "D3"
        idx == 3 && return "G3"
        idx == 4 && return "B3"
        return "E4"
    elseif p == 2
        idx == 0 && return "E♭2"
        idx == 1 && return "A♭2"
        idx == 2 && return "D♭3"
        idx == 3 && return "G♭3"
        idx == 4 && return "B♭3"
        return "E♭4"
    elseif p == 3
        idx == 0 && return "D2"
        idx == 1 && return "G2"
        idx == 2 && return "D3"
        idx == 3 && return "G3"
        idx == 4 && return "B3"
        return "D4"
    elseif p == 4
        idx == 0 && return "D2"
        idx == 1 && return "A2"
        idx == 2 && return "D3"
        idx == 3 && return "G3"
        idx == 4 && return "A3"
        return "D4"
    elseif p == 5
        idx == 0 && return "D2"
        idx == 1 && return "A2"
        idx == 2 && return "D3"
        idx == 3 && return "F♯3"
        idx == 4 && return "A3"
        return "D4"
    elseif p == 6
        idx == 0 && return "E1"
        idx == 1 && return "A1"
        idx == 2 && return "D2"
        return "G2"
    end
    return ""
end

function _peg_num(p::Int64, idx::Int64)::String
    if p == 6
        idx == 0 && return "4"
        idx == 1 && return "3"
        idx == 2 && return "2"
        return "1"
    end
    idx == 0 && return "6"
    idx == 1 && return "5"
    idx == 2 && return "4"
    idx == 3 && return "3"
    idx == 4 && return "2"
    return "1"
end

function _peg_visible_cls(p::Int64, idx::Int64, locked::Int64)::String
    if p == 7
        return "hidden"
    end
    if p == 6 && idx >= 4
        return "hidden"
    end
    if locked == idx
        return "peg-btn peg-btn-active"
    end
    return "peg-btn"
end

@island function GuitarTuner()
    preset, set_preset = create_signal(0)
    a4, set_a4 = create_signal(440)
    locked_str, set_locked_str = create_signal(-1)
    meter_mode, set_meter_mode = create_signal(0)    # 0 = Arc, 1 = Strobe
    theme_dark, set_theme_dark = create_signal(1)    # 1 = Dark, 0 = Light
    ref_sound, set_ref_sound = create_signal(1)      # 1 = Reference pluck on
    menu_open, set_menu_open = create_signal(0)      # 1 = Preset dropdown open

    # Reactive memos for text and attribute bindings
    preset_title = create_memo(() -> _preset_title(preset()))
    preset_notes = create_memo(() -> _preset_notes_short(preset()))
    theme_attr = create_memo(() -> theme_dark() == 1 ? "dark" : "light")
    theme_icon = create_memo(() -> theme_dark() == 1 ? "☀" : "☾")
    menu_cls = create_memo(() -> menu_open() == 1 ? "preset-menu" : "preset-menu hidden")
    menu_exp = create_memo(() -> menu_open() == 1 ? "true" : "false")
    arc_cls = create_memo(() -> meter_mode() == 0 ? "seg-btn seg-btn-active" : "seg-btn")
    strobe_cls = create_memo(() -> meter_mode() == 1 ? "seg-btn seg-btn-active" : "seg-btn")
    auto_cls = create_memo(() -> locked_str() == -1 ? "auto-pill auto-pill-active" : "auto-pill")
    peg_hint_txt = create_memo(() -> preset() == 7 ? "Chromatic mode tracks all 12 semitones" : (locked_str() == -1 ? "Tap a string to lock and hear reference tone" : "String locked · tap again for Auto"))
    ref_cls = create_memo(() -> ref_sound() == 1 ? "ref-toggle ref-toggle-on" : "ref-toggle")
    ref_txt = create_memo(() -> ref_sound() == 1 ? "Tone: On" : "Tone: Off")
    grid_cls = create_memo(() -> preset() == 7 ? "hidden" : "peg-grid")

    opt0_cls = create_memo(() -> preset() == 0 ? "preset-opt preset-opt-active" : "preset-opt")
    opt1_cls = create_memo(() -> preset() == 1 ? "preset-opt preset-opt-active" : "preset-opt")
    opt2_cls = create_memo(() -> preset() == 2 ? "preset-opt preset-opt-active" : "preset-opt")
    opt3_cls = create_memo(() -> preset() == 3 ? "preset-opt preset-opt-active" : "preset-opt")
    opt4_cls = create_memo(() -> preset() == 4 ? "preset-opt preset-opt-active" : "preset-opt")
    opt5_cls = create_memo(() -> preset() == 5 ? "preset-opt preset-opt-active" : "preset-opt")
    opt6_cls = create_memo(() -> preset() == 6 ? "preset-opt preset-opt-active" : "preset-opt")
    opt7_cls = create_memo(() -> preset() == 7 ? "preset-opt preset-opt-active" : "preset-opt")

    peg0_cls = create_memo(() -> _peg_visible_cls(preset(), 0, locked_str()))
    peg1_cls = create_memo(() -> _peg_visible_cls(preset(), 1, locked_str()))
    peg2_cls = create_memo(() -> _peg_visible_cls(preset(), 2, locked_str()))
    peg3_cls = create_memo(() -> _peg_visible_cls(preset(), 3, locked_str()))
    peg4_cls = create_memo(() -> _peg_visible_cls(preset(), 4, locked_str()))
    peg5_cls = create_memo(() -> _peg_visible_cls(preset(), 5, locked_str()))

    peg0_note = create_memo(() -> _peg_note(preset(), 0))
    peg1_note = create_memo(() -> _peg_note(preset(), 1))
    peg2_note = create_memo(() -> _peg_note(preset(), 2))
    peg3_note = create_memo(() -> _peg_note(preset(), 3))
    peg4_note = create_memo(() -> _peg_note(preset(), 4))
    peg5_note = create_memo(() -> _peg_note(preset(), 5))

    peg0_num = create_memo(() -> _peg_num(preset(), 0))
    peg1_num = create_memo(() -> _peg_num(preset(), 1))
    peg2_num = create_memo(() -> _peg_num(preset(), 2))
    peg3_num = create_memo(() -> _peg_num(preset(), 3))
    peg4_num = create_memo(() -> _peg_num(preset(), 4))
    peg5_num = create_memo(() -> _peg_num(preset(), 5))

    create_effect(() -> js(
        "window.__tunerSync&&window.__tunerSync(\$1,\$2,\$3,\$4,\$5,\$6)",
        preset(),
        a4(),
        locked_str(),
        meter_mode(),
        theme_dark(),
        ref_sound(),
    ))

    return Div(
        :class => "tuner-shell",
        :data_tuner_root => "1",
        :data_theme => theme_attr,

        # === Top Studio Bar ===
        Header(
            :class => "tuner-topbar",
            Div(
                :class => "tuner-brand",
                Span(:class => "tuner-brand-mark", :aria_hidden => "true", "♯"),
                Span(:class => "tuner-brand-name", "Guitar Tuner"),
                Span(:class => "tuner-badge-wasm", "Julia WasmGC"),
            ),
            Div(
                :class => "tuner-controls",

                # Tuning Preset Selector
                Div(
                    :class => "preset-wrap",
                    Button(
                        :type => "button",
                        :class => "studio-pill preset-trigger",
                        :aria_haspopup => "listbox",
                        :aria_expanded => menu_exp,
                        :on_click => () -> set_menu_open(menu_open() == 1 ? 0 : 1),
                        Span(:class => "preset-trigger-title", preset_title),
                        Span(:class => "preset-trigger-notes", preset_notes),
                        Span(:class => "preset-caret", "▾"),
                    ),
                    Div(
                        :class => menu_cls,
                        :role => "listbox",
                        Button(
                            :type => "button",
                            :class => opt0_cls,
                            :on_click => () -> begin set_preset(0); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Standard"),
                            Span(:class => "preset-opt-notes", "E A D G B E"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt1_cls,
                            :on_click => () -> begin set_preset(1); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Drop D"),
                            Span(:class => "preset-opt-notes", "D A D G B E"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt2_cls,
                            :on_click => () -> begin set_preset(2); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Half-Step Down"),
                            Span(:class => "preset-opt-notes", "E♭ A♭ D♭ G♭ B♭ E♭"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt3_cls,
                            :on_click => () -> begin set_preset(3); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Open G"),
                            Span(:class => "preset-opt-notes", "D G D G B D"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt4_cls,
                            :on_click => () -> begin set_preset(4); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "DADGAD"),
                            Span(:class => "preset-opt-notes", "D A D G A D"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt5_cls,
                            :on_click => () -> begin set_preset(5); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Open D"),
                            Span(:class => "preset-opt-notes", "D A D F♯ A D"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt6_cls,
                            :on_click => () -> begin set_preset(6); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Bass 4-String"),
                            Span(:class => "preset-opt-notes", "E A D G"),
                        ),
                        Button(
                            :type => "button",
                            :class => opt7_cls,
                            :on_click => () -> begin set_preset(7); set_locked_str(-1); set_menu_open(0) end,
                            Span(:class => "preset-opt-name", "Chromatic"),
                            Span(:class => "preset-opt-notes", "All 12 notes"),
                        ),
                    ),
                ),

                # A4 Calibration Stepper
                Div(
                    :class => "studio-stepper",
                    :title => "Reference pitch A4 calibration (click value to reset to 440 Hz)",
                    Button(
                        :type => "button",
                        :class => "stepper-btn",
                        :aria_label => "Decrease A4 frequency",
                        :on_click => () -> set_a4(a4() > 432 ? a4() - 1 : 432),
                        "−",
                    ),
                    Button(
                        :type => "button",
                        :class => "stepper-val",
                        :aria_label => "Reset A4 to 440 Hz",
                        :on_click => () -> set_a4(440),
                        Span("A4 "),
                        Span(:class => "mono", a4),
                        Span(" Hz"),
                    ),
                    Button(
                        :type => "button",
                        :class => "stepper-btn",
                        :aria_label => "Increase A4 frequency",
                        :on_click => () -> set_a4(a4() < 448 ? a4() + 1 : 448),
                        "+",
                    ),
                ),

                # Meter Mode Segmented Control (Arc vs Strobe)
                Div(
                    :class => "studio-seg",
                    :role => "group",
                    :aria_label => "Meter display mode",
                    Button(
                        :type => "button",
                        :class => arc_cls,
                        :on_click => () -> set_meter_mode(0),
                        "Arc",
                    ),
                    Button(
                        :type => "button",
                        :class => strobe_cls,
                        :on_click => () -> set_meter_mode(1),
                        "Strobe",
                    ),
                ),

                # Studio Theme Toggle
                Button(
                    :type => "button",
                    :class => "studio-icon-btn",
                    :aria_label => "Toggle dark and light studio theme",
                    :title => "Toggle dark / light theme",
                    :on_click => () -> set_theme_dark(theme_dark() == 1 ? 0 : 1),
                    Span(theme_icon),
                ),
            ),
        ),

        # === Main Precision Instrument Face ===
        Section(
            :class => "tuner-main",
            :role => "main",
            Div(
                :class => "tuner-face",
                :data_tuner_face => "1",
                :data_pitch_state => "idle",

                # WasmGC compatibility notice (hidden unless probe fails)
                Div(
                    :id => "wasmgc-unsupported",
                    :class => "tuner-alert hidden",
                    "This browser does not support WebAssembly GC (WasmGC) with js-string builtins yet. Open this app in Chrome 130+, Firefox 134+, Edge 130+, or Safari 26.2+.",
                ),

                # Mic error banner
                Div(:class => "tuner-alert hidden", :data_tuner_error => "1"),

                # HiDPI Canvas2D Gauge (Arc Needle or Strobe Ring)
                Div(
                    :class => "gauge-stage",
                    Canvas(
                        :class => "gauge-canvas",
                        :data_tuner_canvas => "1",
                        :width => "560",
                        :height => "220",
                        :aria_label => "Live pitch gauge",
                    ),
                ),

                # Center Tabular-Nums Digital Readout
                Div(
                    :class => "readout-block",
                    Div(
                        :class => "note-line",
                        Span(:class => "note-glyph", :data_tuner_note => "1", "--"),
                        Span(:class => "note-oct", :data_tuner_oct => "1", ""),
                    ),
                    Div(
                        :class => "status-pill",
                        :data_tuner_status => "1",
                        "READY · ENABLE MIC OR DEMO",
                    ),
                    Div(
                        :class => "meta-row",
                        Span(:class => "meta-hz mono", :data_tuner_hz => "1", "0.00 Hz"),
                        Span(:class => "meta-sep", "·"),
                        Span(:class => "meta-target mono", :data_tuner_target => "1", "A4 = 440 Hz"),
                        Span(:class => "meta-sep", "·"),
                        Span(:class => "meta-dsp mono", :data_tuner_dsp => "1", "Julia WasmGC YIN"),
                    ),
                    Div(
                        :class => "level-track",
                        :aria_hidden => "true",
                        Div(:class => "level-fill", :data_tuner_level => "1"),
                    ),
                ),

                # Headstock String Peg Selector Bar
                Div(
                    :class => "peg-strip",
                    Div(
                        :class => "peg-strip-head",
                        Div(
                            :class => "peg-mode-group",
                            Button(
                                :type => "button",
                                :class => auto_cls,
                                :on_click => () -> set_locked_str(-1),
                                "Auto String",
                            ),
                            Span(:class => "peg-hint", peg_hint_txt),
                        ),
                        Button(
                            :type => "button",
                            :class => ref_cls,
                            :title => "Play plucked reference tone when tapping a string peg",
                            :on_click => () -> set_ref_sound(ref_sound() == 1 ? 0 : 1),
                            Span(ref_txt),
                        ),
                    ),
                    Div(
                        :class => grid_cls,
                        Button(
                            :type => "button",
                            :data_string_peg => "0",
                            :class => peg0_cls,
                            :on_click => () -> set_locked_str(locked_str() == 0 ? -1 : 0),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg0_note),
                            Span(:class => "peg-num", peg0_num),
                        ),
                        Button(
                            :type => "button",
                            :data_string_peg => "1",
                            :class => peg1_cls,
                            :on_click => () -> set_locked_str(locked_str() == 1 ? -1 : 1),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg1_note),
                            Span(:class => "peg-num", peg1_num),
                        ),
                        Button(
                            :type => "button",
                            :data_string_peg => "2",
                            :class => peg2_cls,
                            :on_click => () -> set_locked_str(locked_str() == 2 ? -1 : 2),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg2_note),
                            Span(:class => "peg-num", peg2_num),
                        ),
                        Button(
                            :type => "button",
                            :data_string_peg => "3",
                            :class => peg3_cls,
                            :on_click => () -> set_locked_str(locked_str() == 3 ? -1 : 3),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg3_note),
                            Span(:class => "peg-num", peg3_num),
                        ),
                        Button(
                            :type => "button",
                            :data_string_peg => "4",
                            :class => peg4_cls,
                            :on_click => () -> set_locked_str(locked_str() == 4 ? -1 : 4),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg4_note),
                            Span(:class => "peg-num", peg4_num),
                        ),
                        Button(
                            :type => "button",
                            :data_string_peg => "5",
                            :class => peg5_cls,
                            :on_click => () -> set_locked_str(locked_str() == 5 ? -1 : 5),
                            Span(:class => "peg-dot"),
                            Span(:class => "peg-note mono", peg5_note),
                            Span(:class => "peg-num", peg5_num),
                        ),
                    ),
                ),

                # Primary Action Row
                Div(
                    :class => "action-bar",
                    Button(
                        :type => "button",
                        :class => "btn-primary",
                        :data_tuner_mic => "1",
                        :data_active => "0",
                        :aria_pressed => "false",
                        Span(:class => "live-dot", :data_tuner_mic_dot => "1"),
                        Span(:data_tuner_mic_label => "1", "Enable Microphone"),
                    ),
                    Button(
                        :type => "button",
                        :class => "btn-secondary",
                        :data_tuner_demo => "1",
                        :data_active => "0",
                        :aria_pressed => "false",
                        Span(:data_tuner_demo_label => "1", "Demo Pluck"),
                    ),
                ),
            ),
        ),

        # === Minimal Studio Footer ===
        Footer(
            :class => "tuner-footer",
            Span("Runs 100% locally in your browser · Audio never leaves your device"),
            Span(:class => "footer-links",
                A(:href => "https://github.com/Dale-Black/guitar-tuner", :target => "_blank", :rel => "noopener", "Source"),
                Span(" · "),
                A(:href => "https://snapshot.show", :target => "_blank", :rel => "noopener", "Built with Therapy.jl on snapshot.show"),
            ),
        ),
    )
end
