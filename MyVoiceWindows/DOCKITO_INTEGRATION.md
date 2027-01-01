# Guía de integración de `myvoice-win` en Dockito

Esta guía está escrita específicamente para [`jcv47/dockito`](https://github.com/jcv47/dockito) (`edition = "2024"`, `windows = "0.62"`, dibujo por software BGRA en `src/draw.rs` + vidrio en `src/glass.rs`) para que conectar **dictado global 100% offline** tome lo mínimo posible y mantenga `dockito.exe` por debajo de **~5 MB**.

---

## Qué incluye este crate (`MyVoiceWindows/`)

Todo lo que corre fuera de la UI ya viene listo y probado sin dependencias pesadas (cero `serde`, cero WebView, cero Electron):

| Módulo | Qué resuelve | ¿Requiere Win32? |
| --- | --- | :---: |
| `config.rs` | `VoiceConfig`, `VoiceTrigger`, `HudAppearance`, `HudPosition` con formato `clave = valor` (mismo estilo que `src/config.rs` de Dockito) | No |
| `dsp.rs` | Filtro pasa-altos 80 Hz, remuestreo continuo a 16 kHz mono, curva perceptual de volumen y micro-sonidos WAV en memoria | No |
| `text.rs` | Unión de palabras, espaciado inteligente al cursor, *Context Biasing* e historial circular de 10 dictados | No |
| `models.rs` | Almacén compartido `%LOCALAPPDATA%\TinyASR\models` + URLs oficiales de descarga bajo demanda (nunca se empaquetan los 35 MB en `dockito.exe`) | No |
| `hud_draw.rs` | Renderizador BGRA premultiplicado (`0xAARRGGBB`) compatible 1:1 con `src/draw.rs` de Dockito para dibujar las 6 barras duales animadas | No |
| `engine.rs` | `VoiceEngine` sobre `tinyasr` con *lazy load*, auto-descarga de RAM tras 5 min (`0 MB` en reposo), fusión de chunks, rotación en pausas largas y alerta de micrófono mudo (`> 3.2 s`) | No |
| `win/*` | Captura WASAPI (evitando Bluetooth HFP), hook global `WH_KEYBOARD_LL`, contexto UI Automation (saltando contraseñas), `SendInput Ctrl+V` con defensa UIPI y `PlaySoundW` | Sí (`#[cfg(windows)]`) |

---

## Integración en Dockito (4 pasos)

### 1. Agregar la dependencia en el `Cargo.toml` de Dockito

Como `myvoice-win` usa exactamente `windows = "0.62"` y `edition = "2024"`, **no duplica versiones en `Cargo.lock`**.

> **Nota importante de optimización (evitar clonar 1+ GB):** el repo upstream `dkaraush/tinyasr` guarda los modelos binarios en `models/`. Por eso `myvoice-win` apunta a `tinyasr = { path = "../tinyasr" }` y trae el script [`scripts/fetch_tinyasr_src.sh`](scripts/fetch_tinyasr_src.sh) que hace *sparse checkout* solo de `src/` (~1.4 MB en 2 segundos). En Dockito puedes hacer lo mismo (o copiar solo `tinyasr/src` como crate interno de ~1.4 MB Apache-2.0) para que `cargo build` y GitHub Actions sigan siendo instantáneos:

```toml
[dependencies]
myvoice-win = { path = "../My-Voice/MyVoiceWindows" }
# O en workspace propio de Dockito con tinyasr/src vendoreado (~1.4 MB):
# [patch."https://github.com/dkaraush/tinyasr"]
# tinyasr = { path = "vendor/tinyasr" }
```

Y asegurarse de tener estas dos features de audio/seguridad en `windows = { version = "0.62", features = [...] }` (la mayoría ya están en Dockito):
- `"Win32_Media_Multimedia"` (para `PlaySoundW` en memoria)
- `"Win32_Devices_FunctionDiscovery"` (para leer `PKEY_Device_FriendlyName` de los micrófonos WASAPI)

### 2. Reservar un mensaje `WM_APP` en `src/dock.rs`

Igual que `WM_MEDIA` o `WM_QUICK` en Dockito, el hilo de voz despierta el bucle de UI solo cuando hay un nuevo snapshot (0% CPU en reposo):

```rust
const WM_VOICE: u32 = WM_APP + 12; // ajustar al siguiente índice libre
```

### 3. Crear el adaptador `src/dock/voice.rs`

```rust
use myvoice_win::{
    HudAppearance, ModelStore, SoundCue, VoiceConfig, VoiceEngine, VoicePhase,
    VoiceSnapshot, WaveformAnimator, apply_leading_space, draw_waveform_bgra,
    win::{
        AudioCaptureHandle, DeliveryOutcome, HotkeyAction, HotkeyHookHandle, WinSoundPlayer,
        capture_dictation_context, capture_frontmost_context, deliver_text_to_cursor, install_global_hook,
        start_wasapi_capture,
    },
};
use std::sync::{Arc, Mutex};
use windows::Win32::{Foundation::*, UI::WindowsAndMessaging::PostMessageW};

pub struct DockVoice {
    pub config: VoiceConfig,
    pub snapshot: Arc<Mutex<VoiceSnapshot>>,
    pub animator: WaveformAnimator,
    engine: Arc<VoiceEngine>,
    sound: Arc<WinSoundPlayer>,
    capture: Arc<Mutex<Option<AudioCaptureHandle>>>,
    _hook: HotkeyHookHandle,
}

impl DockVoice {
    pub fn start(dock_hwnd: HWND, wm_voice: u32, config: VoiceConfig) -> Self {
        let snapshot = Arc::new(Mutex::new(VoiceSnapshot::default()));
        let sound = Arc::new(WinSoundPlayer::new());
        let capture: Arc<Mutex<Option<AudioCaptureHandle>>> = Arc::new(Mutex::new(None));
        let hwnd_raw = dock_hwnd.0 as isize;

        // 1. Callback de snapshots -> actualiza estado y despierta el hilo UI de Dockito
        let snap_ref = Arc::clone(&snapshot);
        let on_snapshot = Arc::new(move |snap: VoiceSnapshot| {
            if let Ok(mut guard) = snap_ref.lock() {
                *guard = snap;
            }
            unsafe {
                let _ = PostMessageW(Some(HWND(hwnd_raw as *mut _)), wm_voice, WPARAM(0), LPARAM(0));
            }
        });

        // 2. Callback de texto final -> agrega espacio inteligente y pega en el cursor (Ctrl+V)
        let sound_done = Arc::clone(&sound);
        let play_sounds = config.play_sounds;
        let on_final = Arc::new(move |result: myvoice_win::FinalTranscript| {
            if result.text.is_empty() {
                return;
            }
            sound_done.play(SoundCue::Confirm, play_sounds);
            let ctx = capture_frontmost_context(2);
            let ready = apply_leading_space(&result.text, ctx.char_before_caret);
            match deliver_text_to_cursor(&ready) {
                DeliveryOutcome::Inserted | DeliveryOutcome::Empty => {}
                DeliveryOutcome::CopiedToClipboard(reason) | DeliveryOutcome::Failed(reason) => {
                    // Aquí puedes pasarlo directo al `toast.rs` de Dockito
                    let _ = reason;
                }
            }
        });

        let engine = Arc::new(VoiceEngine::start(
            ModelStore::shared(),
            on_snapshot,
            on_final,
            None,
        ));

        // 3. Hook global de teclado (Ctrl+Ctrl por defecto)
        let eng_hook = Arc::clone(&engine);
        let cap_hook = Arc::clone(&capture);
        let snd_hook = Arc::clone(&sound);
        let cfg_hook = config.clone();
        let recording = Arc::new(std::sync::atomic::AtomicBool::new(false));

        let hook = install_global_hook(
            config.trigger,
            Arc::new(move |action| {
                let is_rec = recording.load(std::sync::atomic::Ordering::SeqCst);
                match action {
                    HotkeyAction::Toggle if !is_rec => {
                        recording.store(true, std::sync::atomic::Ordering::SeqCst);
                        snd_hook.play(SoundCue::Start, cfg_hook.play_sounds);
                        let ctx = capture_dictation_context(&cfg_hook);
                        eng_hook.begin_session(cfg_hook.clone(), Some(ctx));
                        let eng_audio = Arc::clone(&eng_hook);
                        if let Ok(handle) = start_wasapi_capture(
                            cfg_hook.preferred_mic_id.clone(),
                            cfg_hook.avoid_bluetooth_mic,
                            move |pcm, lvl| eng_audio.feed_audio(pcm, lvl),
                        ) {
                            *cap_hook.lock().unwrap() = Some(handle);
                        }
                    }
                    HotkeyAction::Toggle | HotkeyAction::HoldEnd if is_rec => {
                        recording.store(false, std::sync::atomic::Ordering::SeqCst);
                        if let Some(h) = cap_hook.lock().unwrap().take() {
                            h.stop();
                        }
                        eng_hook.finish_session();
                    }
                    HotkeyAction::HoldStart if !is_rec => {
                        recording.store(true, std::sync::atomic::Ordering::SeqCst);
                        snd_hook.play(SoundCue::Start, cfg_hook.play_sounds);
                        let ctx = capture_dictation_context(&cfg_hook);
                        eng_hook.begin_session(cfg_hook.clone(), Some(ctx));
                        let eng_audio = Arc::clone(&eng_hook);
                        if let Ok(handle) = start_wasapi_capture(
                            cfg_hook.preferred_mic_id.clone(),
                            cfg_hook.avoid_bluetooth_mic,
                            move |pcm, lvl| eng_audio.feed_audio(pcm, lvl),
                        ) {
                            *cap_hook.lock().unwrap() = Some(handle);
                        }
                    }
                    HotkeyAction::Cancel if is_rec => {
                        recording.store(false, std::sync::atomic::Ordering::SeqCst);
                        snd_hook.play(SoundCue::Cancel, cfg_hook.play_sounds);
                        if let Some(h) = cap_hook.lock().unwrap().take() {
                            h.stop();
                        }
                        eng_hook.cancel_session();
                    }
                    _ => {}
                }
            }),
        );

        Self {
            config,
            snapshot,
            animator: WaveformAnimator::new(),
            engine,
            sound,
            capture,
            _hook: hook,
        }
    }

    /// Pinta las 6 barras duales directamente en el buffer BGRA de un `Pane` o el notch `top.rs` de Dockito.
    pub fn draw_bars(&mut self, px: &mut [u32], w: i32, h: i32, cx: f32, cy: f32, t_secs: f32) {
        let snap = self.snapshot.lock().unwrap().clone();
        self.animator.ingest_level(snap.audio_level);
        let processing = matches!(snap.phase, VoicePhase::LoadingModel | VoicePhase::Finalizing);
        let fracs = self.animator.bar_fractions(t_secs, processing);
        draw_waveform_bgra(
            px,
            w,
            h,
            cx,
            cy,
            4.2,
            3.4,
            7.0,
            34.0,
            &fracs,
            self.config.appearance,
        );
    }
}
```

### 4. Descarga bajo demanda de los modelos (~33 MB, fuera del `.exe`)

Para que `dockito.exe` se quede en **~4.9 MB**, revisa `ModelStore::shared().is_pack_installed("en-es-it-pt")` la primera vez que el usuario habilite **Dictado** en Ajustes. Si no existe, descarga los archivos de `myvoice_win::PACK_EN_ES_IT_PT` en `%LOCALAPPDATA%\TinyASR\models\` (descomprimiendo cada `.gz`) y comprueba que el SHA-256 de cada archivo coincida con su campo `*_sha256` antes de usarlo.

---

## Impacto medido / estimado en Dockito

| Métrica | Dockito solo (v0.55.0) | Dockito + `myvoice-win` |
| --- | --- | --- |
| Tamaño de `dockito.exe` | `4.30 MB` | **`~4.9 MB`** (`+0.6 MB`, LTO + strip) |
| RAM en reposo (sin dictar) | Igual | **`+0 MB`** (auto-unload tras 5 min) |
| RAM mientras dictas | — | `~150–190 MB` (se libera al descansar) |
| CPU en reposo | `0%` | **`0%`** (hilo dormido en `Condvar`) |
| Modelos en disco (bajo demanda) | `0 MB` | `~35 MB` en `%LOCALAPPDATA%\TinyASR\models` |
| Licencia | Propia de Dockito | `Apache-2.0` (compatible; solo incluir atribución) |

---

## Pruebas locales del crate (corren incluso en macOS/Linux)

```bash
cargo test --manifest-path MyVoiceWindows/Cargo.toml
```
