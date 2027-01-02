//! `myvoice-win` — Motor de dictado global 100% offline en Rust puro para Windows,
//! diseñado para integrarse directamente en **Dockito** (`jcv47/dockito`) o en una app standalone.
//!
//! ## Estructura del crate
//! - [`config`]: preferencias `clave = valor` compatibles con `src/config.rs` de Dockito (sin `serde`).
//! - [`dsp`]: filtro pasa-altos 80 Hz, remuestreo continuo a 16 kHz mono, curva perceptual y micro-sonidos WAV.
//! - [`text`]: unión de palabras, espaciado inteligente al cursor, Context Biasing e historial reciente.
//! - [`models`]: almacén compartido `%LOCALAPPDATA%\TinyASR\models` + manifiesto de descarga bajo demanda.
//! - [`hud_draw`]: renderizador BGRA premultiplicado (sin Win32) listo para `src/draw.rs` y `src/glass.rs` de Dockito.
//! - [`engine`]: controlador streaming hilo-seguro sobre `tinyasr` con rotación en pausas, alerta de silencio y auto-unload.
//! - `win` (`#[cfg(windows)]`): captura WASAPI (evitando Bluetooth HFP), hook global `WH_KEYBOARD_LL`,
//!   contexto de ventana UI Automation (saltando contraseñas), pegado `SendInput Ctrl+V` con defensa UIPI y `PlaySoundW`.

pub mod config;
pub mod dsp;
pub mod engine;
pub mod hud_draw;
pub mod models;
pub mod text;

#[cfg(windows)]
pub mod win;

pub use config::{HudAppearance, HudPosition, VoiceConfig, VoiceTrigger};
pub use dsp::{HighPass80Hz, Resampler16k, SoundCue, compute_normalized_level, synthesize_cue_wav};
pub use engine::{FinalTranscript, VoiceEngine, VoicePhase, VoiceSnapshot};
pub use hud_draw::{WaveformAnimator, draw_waveform_bgra, fill_rounded_rect_bgra, palette};
pub use models::{ModelDownloadSpec, ModelPack, ModelStore, PACK_EN_ES_IT_PT};
pub use text::{LiveCaretContext, VoiceHistory, apply_leading_space, build_context_sources, join_words};

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;
    use tinyasr::Word;

    #[test]
    fn config_kv_roundtrip_matches_dockito_style() {
        let mut cfg = VoiceConfig::default();
        cfg.language = "en".into();
        cfg.trigger = VoiceTrigger::HoldRightAlt;
        cfg.appearance = HudAppearance::Light;
        cfg.hud_position = HudPosition::Custom;
        cfg.custom_hud_pos = Some((0.75, 0.25));
        cfg.compact_hud = true;
        cfg.personal_dictionary = vec!["Dockito".into(), "My-Voice".into(), "Rust".into()];

        let serialized = cfg.to_kv();
        let parsed = VoiceConfig::parse_kv(&serialized);
        assert_eq!(parsed, cfg);
    }

    #[test]
    fn caret_leading_space_and_sentence_repair() {
        assert_eq!(apply_leading_space("Esto es", Some('E')), " Esto es");
        assert_eq!(apply_leading_space("Esto es", Some('.')), " Esto es");
        assert_eq!(apply_leading_space("Esto es", Some(' ')), "Esto es");
        assert_eq!(apply_leading_space("Esto es", Some('(')), "Esto es");
        assert_eq!(apply_leading_space(", claro", Some('a')), ", claro");
        assert_eq!(apply_leading_space("Hola", None), "Hola");

        let words = vec![
            Word { text: "situación.Buscará".into(), start: 0.0, end: 0.5, join: false },
            Word { text: "el".into(), start: 0.5, end: 0.7, join: false },
            Word { text: "gol".into(), start: 0.7, end: 1.0, join: false },
            Word { text: "!".into(), start: 1.0, end: 1.1, join: false },
        ];
        assert_eq!(join_words(&words), "situación. Buscará el gol!");
    }

    #[test]
    fn resampler_48k_stereo_to_16k_mono_and_wav_cues() {
        let mut rs = Resampler16k::new(48_000, 2);
        // 4800 frames a 48 kHz estéreo (100 ms) -> ~1600 muestras a 16 kHz mono
        let mut input = Vec::with_capacity(4800 * 2);
        for i in 0..4800 {
            let v = (2.0 * std::f32::consts::PI * 440.0 * (i as f32) / 48_000.0).sin() * 0.25;
            input.push(v);
            input.push(v);
        }
        let mut out = rs.push_interleaved_f32(&input);
        out.extend(rs.flush());
        assert!((out.len() as isize - 1600).abs() <= 2, "got {} samples", out.len());

        let lvl = compute_normalized_level(&out);
        assert!(lvl > 0.4 && lvl <= 1.0, "level was {lvl}");

        for cue in [SoundCue::Start, SoundCue::Confirm, SoundCue::Cancel] {
            let wav = synthesize_cue_wav(cue);
            assert_eq!(&wav[0..4], b"RIFF");
            assert_eq!(&wav[8..12], b"WAVE");
            assert!(wav.len() > 2_000);
        }
    }

    #[test]
    fn history_deduplicates_and_caps() {
        let mut hist = VoiceHistory::new(3);
        hist.record("Uno");
        hist.record("Dos");
        hist.record("Tres");
        hist.record("Dos");
        assert_eq!(hist.items(), &["Dos", "Tres", "Uno"]);
        hist.record("Cuatro");
        assert_eq!(hist.items(), &["Cuatro", "Dos", "Tres"]);
    }

    #[test]
    fn waveform_bgra_draws_non_empty_pixels() {
        let mut animator = WaveformAnimator::new();
        animator.ingest_level(0.7);
        let fracs = animator.bar_fractions(1.25, false);
        let mut buf = vec![0u32; 80 * 48];
        draw_waveform_bgra(
            &mut buf,
            80,
            48,
            40.0,
            24.0,
            4.2,
            3.4,
            7.0,
            36.0,
            &fracs,
            HudAppearance::Glass,
        );
        let lit = buf.iter().filter(|&&p| (p >> 24) > 200).count();
        assert!(lit > 120, "expected lit waveform pixels, got {lit}");
    }

    #[test]
    fn engine_detects_silent_mic_and_clears_when_models_installed() {
        // Hasta 30 s por espera: en un equipo cargado, abrir el modelo y procesar el audio tarda bastante más.
        const WAIT_STEPS: u32 = 600;
        let store = ModelStore::shared();
        if !store.is_pack_installed("en-es-it-pt") {
            return;
        }

        let is_listening = Arc::new(Mutex::new(false));
        let saw_silent = Arc::new(Mutex::new(false));
        let cleared = Arc::new(Mutex::new(false));
        let finished = Arc::new(Mutex::new(false));

        let l1 = Arc::clone(&is_listening);
        let s1 = Arc::clone(&saw_silent);
        let c1 = Arc::clone(&cleared);
        let f1 = Arc::clone(&finished);

        let engine = VoiceEngine::start(
            store,
            Arc::new(move |snap| {
                if snap.phase == VoicePhase::Listening {
                    *l1.lock().unwrap() = true;
                }
                if snap.is_microphone_silent {
                    *s1.lock().unwrap() = true;
                } else if *s1.lock().unwrap() && snap.phase == VoicePhase::Listening {
                    *c1.lock().unwrap() = true;
                }
            }),
            Arc::new(move |_res| {
                *f1.lock().unwrap() = true;
            }),
            None,
        );

        engine.begin_session(VoiceConfig::default(), None);
        for _ in 0..WAIT_STEPS {
            if *is_listening.lock().unwrap() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(*is_listening.lock().unwrap(), "session never entered Listening");

        // 4.0 s de silencio puro -> debe activar alerta de micrófono mudo
        let silence = vec![0.0f32; 8_000];
        for _ in 0..8 {
            engine.feed_audio(&silence, 0.0);
        }
        for _ in 0..WAIT_STEPS {
            if *saw_silent.lock().unwrap() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }

        // Señal audible -> debe limpiar la alerta
        let voice = vec![0.08f32; 3_200];
        engine.feed_audio(&voice, compute_normalized_level(&voice));
        for _ in 0..WAIT_STEPS {
            if *cleared.lock().unwrap() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }

        engine.finish_session();
        for _ in 0..WAIT_STEPS {
            if *finished.lock().unwrap() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }

        assert!(*saw_silent.lock().unwrap(), "expected silent mic alert after >3.2s");
        assert!(*cleared.lock().unwrap(), "expected alert to clear once audio arrived");
        assert!(*finished.lock().unwrap(), "expected final transcript callback");
    }

    /// Motor con los modelos instalados que guarda cada snapshot, o `None` si no hay modelos.
    fn engine_with_snapshots() -> Option<(VoiceEngine, Arc<Mutex<Vec<VoiceSnapshot>>>, Arc<Mutex<usize>>)> {
        let store = ModelStore::shared();
        if !store.is_pack_installed("en-es-it-pt") {
            return None;
        }
        let snapshots = Arc::new(Mutex::new(Vec::new()));
        let finals = Arc::new(Mutex::new(0));
        let (s, f) = (Arc::clone(&snapshots), Arc::clone(&finals));
        let engine = VoiceEngine::start(
            store,
            Arc::new(move |snap| s.lock().unwrap().push(snap)),
            Arc::new(move |_| *f.lock().unwrap() += 1),
            None,
        );
        Some((engine, snapshots, finals))
    }

    fn wait_until(what: &str, condition: impl Fn() -> bool) {
        for _ in 0..600 {
            if condition() {
                return;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("no ocurrió: {what}");
    }

    #[test]
    fn audio_sent_while_the_model_loads_is_kept_and_sessions_do_not_mix() {
        let Some((engine, snapshots, finals)) = engine_with_snapshots() else { return };
        let second = vec![0.0f32; 16_000];

        engine.feed_audio(&second, 0.0); // Antes de empezar: se ignora.
        engine.begin_session(VoiceConfig::default(), None);
        engine.feed_audio(&second, 0.0);
        engine.finish_session();
        engine.begin_session(VoiceConfig::default(), None);
        engine.feed_audio(&second, 0.0);
        engine.feed_audio(&second, 0.0);
        engine.finish_session();
        wait_until("terminar ambos dictados", || *finals.lock().unwrap() == 2);

        let durations: Vec<f64> = snapshots
            .lock()
            .unwrap()
            .iter()
            .filter(|s| s.phase == VoicePhase::Finalizing)
            .map(|s| s.elapsed_secs)
            .collect();
        assert_eq!(durations, [1.0, 2.0]);
    }

    #[test]
    fn a_microphone_that_delivers_nothing_or_is_unplugged_raises_the_alert() {
        let Some((engine, snapshots, _)) = engine_with_snapshots() else { return };
        let last_silent = || snapshots.lock().unwrap().last().is_some_and(|s| s.is_microphone_silent);

        engine.begin_session(VoiceConfig::default(), None);
        wait_until("avisar sin recibir audio", last_silent);
        engine.feed_audio(&[0.08; 3_200], 0.5);
        wait_until("quitar el aviso al llegar voz", || !last_silent());
        wait_until("avisar al desconectar el micrófono", last_silent);
        engine.cancel_session();
    }
}
