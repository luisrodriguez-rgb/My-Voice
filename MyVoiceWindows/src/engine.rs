//! Motor de dictado en streaming (`VoiceEngine`) sobre `tinyasr` en Rust puro.
//!
//! Características portadas 1:1 desde la versión macOS (`DictationCoordinator`):
//! - Carga diferida (*lazy load*) + descarga automática de RAM en reposo (`0 MB` inactivo).
//! - Fusión de chunks (*coalescing*) para evitar colas atrasadas si un rescore beam-4 tarda más.
//! - Rotación de sesión en pausas naturales (135 s–185 s) + tope de seguridad de 10 min.
//! - Alerta de micrófono si pasan `3.2 s` sin señal audible, o `2 s` sin recibir audio a mitad del dictado.
//! - Callback ligero de `VoiceSnapshot` para despertar el bucle Win32 de Dockito con `PostMessageW`.

use crate::{
    config::VoiceConfig,
    models::ModelStore,
    text::{LiveCaretContext, build_context_sources, join_words},
};
use std::{
    collections::VecDeque,
    sync::{
        Arc, Condvar, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use tinyasr::{Event, Models, Options, SAMPLE_RATE, Session, Word};

const MAX_TOTAL_RECORDING_SECS: f64 = 600.0;
const SILENT_WARNING_SECS: f64 = 3.2;
const AUDIBLE_LEVEL_THRESHOLD: f32 = 0.025;
/// WASAPI entrega un bloque cada ~10 ms: un hueco así significa que el micrófono ya no está.
const STALLED_AUDIO: Duration = Duration::from_secs(2);
const WATCHDOG_INTERVAL: Duration = Duration::from_millis(500);

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum VoicePhase {
    Idle,
    LoadingModel,
    Listening,
    Finalizing,
    Error(String),
}

/// Estado inmutable emitido hacia el HUD / Dockito en cada actualización.
#[derive(Clone, PartialEq, Debug)]
pub struct VoiceSnapshot {
    pub phase: VoicePhase,
    pub live_text: String,
    pub audio_level: f32,
    pub language: String,
    pub elapsed_secs: f64,
    /// `true` si el micrófono está mudo, es el incorrecto o dejó de entregar audio.
    pub is_microphone_silent: bool,
}

impl Default for VoiceSnapshot {
    fn default() -> Self {
        Self {
            phase: VoicePhase::Idle,
            live_text: String::new(),
            audio_level: 0.0,
            language: "es".into(),
            elapsed_secs: 0.0,
            is_microphone_silent: false,
        }
    }
}

/// Evento final tras detener una sesión (listo para insertar con `Ctrl+V` o notificar a Dockito).
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct FinalTranscript {
    pub text: String,
    pub language: String,
    pub elapsed_ms: u64,
}

pub type SnapshotCallback = Arc<dyn Fn(VoiceSnapshot) + Send + Sync>;
pub type FinalCallback = Arc<dyn Fn(FinalTranscript) + Send + Sync>;
pub type SafetyLimitCallback = Arc<dyn Fn() + Send + Sync>;

enum Command {
    Preload,
    Begin {
        config: VoiceConfig,
        live_context: Option<LiveCaretContext>,
    },
    Finish,
    Cancel,
    UnloadModel,
    Shutdown,
    Audio {
        samples: Vec<f32>,
        peak: f32,
    },
}

/// Cola única y ordenada: el audio de un dictado nunca se mezcla con el del anterior, aunque el motor
/// vaya atrasado o todavía esté cargando el modelo.
struct SharedQueue {
    commands: VecDeque<Command>,
    /// Solo hay dictado, y por tanto se guarda audio, entre `begin_session` y `finish`/`cancel`.
    accepts_audio: bool,
}

impl SharedQueue {
    fn push_audio(&mut self, samples_16k: &[f32], level: f32) -> bool {
        if !self.accepts_audio || samples_16k.is_empty() {
            return false;
        }
        // Fusiona bloques seguidos para no acumular retraso si una decodificación tarda más.
        if let Some(Command::Audio { samples, peak }) = self.commands.back_mut() {
            samples.extend_from_slice(samples_16k);
            *peak = peak.max(level);
        } else {
            self.commands.push_back(Command::Audio {
                samples: samples_16k.to_vec(),
                peak: level,
            });
        }
        true
    }

    /// Descarta el audio pendiente del dictado en curso, sin tocar el de uno anterior que aún se procesa.
    fn discard_current_audio(&mut self) {
        let start = self
            .commands
            .iter()
            .rposition(|c| matches!(c, Command::Begin { .. }))
            .unwrap_or(0);
        let mut index = 0;
        self.commands.retain(|c| {
            let keep = index < start || !matches!(c, Command::Audio { .. });
            index += 1;
            keep
        });
    }
}

struct SessionBuffers {
    committed_words: Vec<Word>,
    open_words: Vec<Word>,
    tail_words: Vec<Word>,
    session_audio_secs: f64,
}

impl SessionBuffers {
    fn new() -> Self {
        Self {
            committed_words: Vec::new(),
            open_words: Vec::new(),
            tail_words: Vec::new(),
            session_audio_secs: 0.0,
        }
    }

    fn apply_events(&mut self, events: Vec<Event>) -> bool {
        let mut at_natural_boundary = false;
        for ev in events {
            match ev {
                Event::Commit(words) => {
                    self.committed_words.extend(words);
                    if self.open_words.is_empty() && self.tail_words.is_empty() {
                        at_natural_boundary = true;
                    }
                }
                Event::Replace(words) => {
                    self.committed_words = words;
                }
                Event::Partial { open, tail } => {
                    self.open_words = open;
                    self.tail_words = tail;
                }
                Event::Eou { p, .. } => {
                    if p > 0.5 {
                        at_natural_boundary = true;
                    }
                }
            }
        }
        at_natural_boundary
    }

    fn committed_text(&self) -> String {
        join_words(&self.committed_words)
    }

    fn current_text(&self) -> String {
        let mut all = Vec::with_capacity(
            self.committed_words.len() + self.open_words.len() + self.tail_words.len(),
        );
        all.extend_from_slice(&self.committed_words);
        all.extend_from_slice(&self.open_words);
        all.extend_from_slice(&self.tail_words);
        join_words(&all)
    }
}

/// Controlador principal hilo-seguro de `myvoice-win`.
///
/// Su hilo interno duerme en `Condvar` (0% CPU) mientras no estés dictando.
pub struct VoiceEngine {
    shared: Arc<(Mutex<SharedQueue>, Condvar)>,
    running: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl VoiceEngine {
    pub fn start(
        model_store: ModelStore,
        on_snapshot: SnapshotCallback,
        on_final: FinalCallback,
        on_safety_limit: Option<SafetyLimitCallback>,
    ) -> Self {
        let shared = Arc::new((
            Mutex::new(SharedQueue {
                commands: VecDeque::new(),
                accepts_audio: false,
            }),
            Condvar::new(),
        ));
        let running = Arc::new(AtomicBool::new(true));

        let worker_shared = Arc::clone(&shared);
        let worker_running = Arc::clone(&running);

        let handle = thread::Builder::new()
            .name("myvoice-asr".into())
            .spawn(move || {
                worker_loop(
                    model_store,
                    worker_shared,
                    worker_running,
                    on_snapshot,
                    on_final,
                    on_safety_limit,
                );
            })
            .expect("failed to spawn myvoice-asr worker thread");

        Self {
            shared,
            running,
            worker: Some(handle),
        }
    }

    /// Precarga silenciosamente el modelo en segundo plano (opcional).
    pub fn preload(&self) {
        self.push_command(Command::Preload);
    }

    /// Inicia una nueva sesión de dictado en vivo con la configuración y contexto de ventana actuales.
    ///
    /// Desde que retorna se puede enviar audio: se guarda mientras carga el modelo, sin perder el comienzo.
    pub fn begin_session(&self, config: VoiceConfig, live_context: Option<LiveCaretContext>) {
        self.update_queue(|q| {
            q.accepts_audio = true;
            q.commands.push_back(Command::Begin { config, live_context });
        });
    }

    /// Empuja audio 16 kHz mono `f32` capturado desde WASAPI. Se ignora si no hay un dictado en curso.
    pub fn feed_audio(&self, samples_16k: &[f32], level: f32) {
        let (lock, cv) = &*self.shared;
        if let Ok(mut q) = lock.lock()
            && q.push_audio(samples_16k, level)
        {
            cv.notify_one();
        }
    }

    /// Finaliza la sesión actual, procesa las últimas muestras y entrega `FinalTranscript` al callback.
    pub fn finish_session(&self) {
        self.update_queue(|q| {
            q.accepts_audio = false;
            q.commands.push_back(Command::Finish);
        });
    }

    /// Cancela inmediatamente sin emitir texto.
    pub fn cancel_session(&self) {
        self.update_queue(|q| {
            q.accepts_audio = false;
            q.discard_current_audio();
            q.commands.push_back(Command::Cancel);
        });
    }

    /// Libera los modelos de RAM manualmente (`0 MB` en reposo).
    pub fn unload_model(&self) {
        self.push_command(Command::UnloadModel);
    }

    fn push_command(&self, cmd: Command) {
        self.update_queue(|q| q.commands.push_back(cmd));
    }

    fn update_queue(&self, change: impl FnOnce(&mut SharedQueue)) {
        let (lock, cv) = &*self.shared;
        if let Ok(mut q) = lock.lock() {
            change(&mut q);
            cv.notify_one();
        }
    }
}

impl Drop for VoiceEngine {
    fn drop(&mut self) {
        self.running.store(false, Ordering::SeqCst);
        // Al cerrar no interesa transcribir lo que quede en cola.
        self.update_queue(|q| {
            q.accepts_audio = false;
            q.commands.clear();
            q.commands.push_back(Command::Shutdown);
        });
        if let Some(handle) = self.worker.take() {
            let _ = handle.join();
        }
    }
}

fn worker_loop(
    store: ModelStore,
    shared: Arc<(Mutex<SharedQueue>, Condvar)>,
    running: Arc<AtomicBool>,
    on_snapshot: SnapshotCallback,
    on_final: FinalCallback,
    on_safety_limit: Option<SafetyLimitCallback>,
) {
    let mut loaded_models: Option<(String, Models)> = None;
    let mut last_idle_config = VoiceConfig::default();
    let mut idle_deadline: Option<Instant> = None;

    while running.load(Ordering::SeqCst) {
        let next_cmd = {
            let (lock, cv) = &*shared;
            let mut q = lock.lock().unwrap();
            loop {
                if let Some(cmd) = q.commands.pop_front() {
                    break Some(cmd);
                }
                if !running.load(Ordering::SeqCst) {
                    break None;
                }
                if let Some(deadline) = idle_deadline {
                    let now = Instant::now();
                    if now >= deadline {
                        idle_deadline = None;
                        loaded_models = None;
                        continue;
                    }
                    let (guard, _) = cv.wait_timeout(q, deadline - now).unwrap();
                    q = guard;
                } else {
                    q = cv.wait(q).unwrap();
                }
            }
        };

        let Some(cmd) = next_cmd else { break };
        match cmd {
            Command::Shutdown => break,
            Command::UnloadModel => {
                loaded_models = None;
                idle_deadline = None;
            }
            Command::Preload => {
                let _ = ensure_loaded(&store, &last_idle_config, &mut loaded_models);
                idle_deadline = idle_deadline_after(&last_idle_config);
            }
            // Audio de un dictado que no llegó a abrirse (por ejemplo, porque faltan los modelos).
            Command::Audio { .. } => {}
            Command::Cancel | Command::Finish => {
                on_snapshot(VoiceSnapshot {
                    phase: VoicePhase::Idle,
                    language: last_idle_config.language.clone(),
                    ..Default::default()
                });
            }
            Command::Begin {
                config,
                live_context,
            } => {
                idle_deadline = None;
                last_idle_config = config.clone();

                let needs_load = loaded_models
                    .as_ref()
                    .is_none_or(|(pack, _)| pack != &config.model_pack);
                if needs_load {
                    on_snapshot(VoiceSnapshot {
                        phase: VoicePhase::LoadingModel,
                        language: config.language.clone(),
                        ..Default::default()
                    });
                }

                if let Err(err) = ensure_loaded(&store, &config, &mut loaded_models) {
                    on_snapshot(VoiceSnapshot {
                        phase: VoicePhase::Error(err),
                        language: config.language.clone(),
                        ..Default::default()
                    });
                    continue;
                }

                if let Some((_, ref models)) = loaded_models {
                    run_active_session(
                        models,
                        &config,
                        live_context.as_ref(),
                        &shared,
                        &on_snapshot,
                        &on_final,
                        on_safety_limit.as_ref(),
                    );
                }

                idle_deadline = idle_deadline_after(&config);
            }
        }
    }
}

fn idle_deadline_after(config: &VoiceConfig) -> Option<Instant> {
    (config.idle_unload_secs > 0).then(|| Instant::now() + Duration::from_secs(config.idle_unload_secs))
}

fn ensure_loaded(
    store: &ModelStore,
    config: &VoiceConfig,
    slot: &mut Option<(String, Models)>,
) -> Result<(), String> {
    if slot.as_ref().is_some_and(|(p, _)| p == &config.model_pack) {
        return Ok(());
    }
    let pack = store.resolve_pack(&config.model_pack)?;
    let mut models = Models::load_file(&pack.asr_path, &pack.vad_path).map_err(String::from)?;
    if let Some(ref para) = pack.para_path {
        let _ = models.set_para_file(Some(para));
    }

    let threads = if config.threads > 0 {
        config.threads
    } else {
        std::thread::available_parallelism()
            .map(|n| n.get().clamp(1, 4))
            .unwrap_or(4)
    };
    models.set_threads(threads);

    *slot = Some((config.model_pack.clone(), models));
    Ok(())
}

fn make_session<'m>(
    models: &'m Models,
    config: &VoiceConfig,
    live_context: Option<&LiveCaretContext>,
) -> Result<(Session<'m>, String), String> {
    let available = models.langs();
    let lang = if available.contains(&config.language.as_str()) {
        config.language.clone()
    } else {
        available
            .first()
            .map(|s| (*s).to_string())
            .unwrap_or_else(|| config.language.clone())
    };

    let t0 = Instant::now();
    let opts = Options {
        clock: Some(Box::new(move || t0.elapsed().as_secs_f64())),
        decode_rtf: 0.1,
        beam: config.beam_width.clamp(1, 8),
        low_cpu: false,
    };

    let mut session = Session::new(models, &lang, opts)?;
    let owned_sources = build_context_sources(
        &config.personal_dictionary,
        live_context,
        config.use_live_window_context,
    );
    if !owned_sources.is_empty() {
        let refs: Vec<(&str, f32)> = owned_sources
            .iter()
            .map(|(s, w)| (s.as_str(), *w))
            .collect();
        session.set_context(&refs, config.context_score);
    }
    Ok((session, lang))
}

fn run_active_session(
    models: &Models,
    config: &VoiceConfig,
    live_context: Option<&LiveCaretContext>,
    shared: &Arc<(Mutex<SharedQueue>, Condvar)>,
    on_snapshot: &SnapshotCallback,
    on_final: &FinalCallback,
    on_safety_limit: Option<&SafetyLimitCallback>,
) {
    let (mut session, active_lang) = match make_session(models, config, live_context) {
        Ok(pair) => pair,
        Err(err) => {
            on_snapshot(VoiceSnapshot {
                phase: VoicePhase::Error(err),
                language: config.language.clone(),
                ..Default::default()
            });
            return;
        }
    };

    let mut bufs = SessionBuffers::new();
    let mut rotated_segments: Vec<String> = Vec::new();
    let mut total_elapsed_secs = 0.0f64;
    let mut has_detected_audio = false;
    let mut last_emitted_text = String::new();
    let mut last_silent_flag = false;
    let mut last_emit: Option<Instant> = None;
    let mut safety_fired = false;
    let listening_since = Instant::now();
    let mut last_audio = listening_since;

    on_snapshot(VoiceSnapshot {
        phase: VoicePhase::Listening,
        live_text: String::new(),
        audio_level: 0.0,
        language: active_lang.clone(),
        elapsed_secs: 0.0,
        is_microphone_silent: false,
    });

    loop {
        let cmd = {
            let (lock, cv) = &**shared;
            let mut q = lock.lock().unwrap();
            // Despierta también sin novedades, para detectar un micrófono que no entrega nada.
            if q.commands.is_empty() {
                q = cv.wait_timeout(q, WATCHDOG_INTERVAL).unwrap().0;
            }
            q.commands.pop_front()
        };

        let mut level = 0.0;
        let mut received_audio = false;
        if let Some(Command::Audio { samples, peak }) = &cmd {
            level = *peak;
            received_audio = true;
            last_audio = Instant::now();
            let events = session.push(samples);
            let at_boundary = bufs.apply_events(events);
            let chunk_secs = samples.len() as f64 / SAMPLE_RATE as f64;
            bufs.session_audio_secs += chunk_secs;
            total_elapsed_secs += chunk_secs;

            // Rotación segura en pausas largas (Issues #72/#127)
            if config.max_session_secs > 0.0 {
                let soft_limit = (config.max_session_secs - 15.0).max(30.0);
                let hard_limit = config.max_session_secs + 35.0;
                let should_rotate =
                    (bufs.session_audio_secs >= soft_limit && at_boundary)
                        || bufs.session_audio_secs >= hard_limit;
                if should_rotate {
                    let finish_events = session.finish();
                    bufs.apply_events(finish_events);
                    let seg = bufs.committed_text();
                    if !seg.is_empty() {
                        rotated_segments.push(seg);
                    }
                    if let Ok((next_session, _)) = make_session(models, config, live_context) {
                        session = next_session;
                        bufs = SessionBuffers::new();
                    }
                }
            }
        }

        // El audio recibido puede ir por delante del reloj (se acumula al cargar) y se detiene si se desconecta
        // el micrófono: los límites de tiempo usan el que vaya más avanzado.
        let elapsed = total_elapsed_secs.max(listening_since.elapsed().as_secs_f64());
        let combined = combine_text(&rotated_segments, &bufs.current_text());
        if level >= AUDIBLE_LEVEL_THRESHOLD || !combined.is_empty() {
            has_detected_audio = true;
        }
        let silent = if has_detected_audio {
            last_audio.elapsed() >= STALLED_AUDIO
        } else {
            elapsed >= SILENT_WARNING_SECS
        };

        if combined != last_emitted_text
            || silent != last_silent_flag
            || (received_audio && last_emit.is_none_or(|at| at.elapsed() >= Duration::from_millis(45)))
        {
            last_emitted_text = combined.clone();
            last_silent_flag = silent;
            last_emit = Some(Instant::now());
            on_snapshot(VoiceSnapshot {
                phase: VoicePhase::Listening,
                live_text: combined,
                audio_level: level,
                language: active_lang.clone(),
                elapsed_secs: total_elapsed_secs,
                is_microphone_silent: silent,
            });
        }

        if elapsed >= MAX_TOTAL_RECORDING_SECS && !safety_fired {
            safety_fired = true;
            if let Some(cb) = on_safety_limit {
                cb();
            }
        }

        if let Some(cmd) = cmd {
            match cmd {
                Command::Finish => {
                    on_snapshot(VoiceSnapshot {
                        phase: VoicePhase::Finalizing,
                        live_text: combine_text(&rotated_segments, &bufs.current_text()),
                        audio_level: 0.0,
                        language: active_lang.clone(),
                        elapsed_secs: total_elapsed_secs,
                        is_microphone_silent: false,
                    });

                    let finish_events = session.finish();
                    bufs.apply_events(finish_events);
                    let last_seg = bufs.committed_text();
                    if !last_seg.is_empty() {
                        rotated_segments.push(last_seg);
                    }
                    let mut final_text = rotated_segments.join(" ").trim().to_string();
                    if config.append_trailing_space && !final_text.is_empty() {
                        final_text.push(' ');
                    }

                    on_snapshot(VoiceSnapshot {
                        phase: VoicePhase::Idle,
                        language: active_lang.clone(),
                        ..Default::default()
                    });
                    on_final(FinalTranscript {
                        text: final_text,
                        language: active_lang,
                        elapsed_ms: (total_elapsed_secs * 1000.0) as u64,
                    });
                    return;
                }
                Command::Cancel | Command::Shutdown => {
                    on_snapshot(VoiceSnapshot {
                        phase: VoicePhase::Idle,
                        language: active_lang,
                        ..Default::default()
                    });
                    return;
                }
                Command::Audio { .. }
                | Command::Begin { .. }
                | Command::Preload
                | Command::UnloadModel => {}
            }
        }
    }
}

fn combine_text(rotated: &[String], current: &str) -> String {
    if rotated.is_empty() {
        return current.trim().to_string();
    }
    let mut parts: Vec<&str> = rotated.iter().map(String::as_str).collect();
    if !current.trim().is_empty() {
        parts.push(current.trim());
    }
    parts.join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn queue() -> SharedQueue {
        SharedQueue { commands: VecDeque::new(), accepts_audio: false }
    }

    fn begin(q: &mut SharedQueue) {
        q.accepts_audio = true;
        q.commands.push_back(Command::Begin { config: VoiceConfig::default(), live_context: None });
    }

    fn queued_samples(q: &SharedQueue) -> Vec<usize> {
        q.commands
            .iter()
            .filter_map(|c| match c {
                Command::Audio { samples, .. } => Some(samples.len()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn audio_outside_a_session_is_not_stored() {
        let mut q = queue();
        assert!(!q.push_audio(&[0.1; 160], 0.5));
        assert!(q.commands.is_empty());
    }

    #[test]
    fn consecutive_chunks_are_merged_but_sessions_are_not() {
        let mut q = queue();
        begin(&mut q);
        q.push_audio(&[0.1; 160], 0.2);
        q.push_audio(&[0.1; 160], 0.5);
        q.commands.push_back(Command::Finish);
        begin(&mut q);
        q.push_audio(&[0.1; 80], 0.1);
        assert_eq!(queued_samples(&q), [320, 80]);
    }

    #[test]
    fn cancelling_keeps_the_audio_of_the_previous_dictation() {
        let mut q = queue();
        begin(&mut q);
        q.push_audio(&[0.1; 160], 0.2);
        q.commands.push_back(Command::Finish);
        begin(&mut q);
        q.push_audio(&[0.1; 80], 0.1);
        q.discard_current_audio();
        assert_eq!(queued_samples(&q), [160]);
    }
}
