//! Configuración de `myvoice-win` en formato `clave = valor` (sin `serde` ni Win32).
//! Diseñada para convivir directamente con `src/config.rs` de Dockito y probarse en cualquier SO.

/// Atajo global para iniciar/detener el dictado en Windows sin chocar con la tecla Win.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum VoiceTrigger {
    /// Pulsar `Ctrl Izq + Ctrl Der` a la vez (por defecto en Windows: cero choques con Inicio).
    BothCtrls,
    /// Pulsar `Alt Izq + Alt Der (AltGr)` a la vez.
    BothAlts,
    /// Doble toque rápido en `Alt Derecho` (una sola mano).
    DoubleRightAlt,
    /// Mantener `Alt Derecho` mientras hablas y soltar para insertar (Push-to-Talk).
    HoldRightAlt,
    /// Clásico `Ctrl + Alt + Espacio`.
    CtrlAltSpace,
}

impl VoiceTrigger {
    pub fn as_key(self) -> &'static str {
        match self {
            Self::BothCtrls => "ctrl_ctrl",
            Self::BothAlts => "alt_alt",
            Self::DoubleRightAlt => "alt_der_x2",
            Self::HoldRightAlt => "hold_alt_der",
            Self::CtrlAltSpace => "ctrl_alt_space",
        }
    }

    pub fn from_key(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "alt_alt" => Self::BothAlts,
            "alt_der_x2" => Self::DoubleRightAlt,
            "hold_alt_der" => Self::HoldRightAlt,
            "ctrl_alt_space" => Self::CtrlAltSpace,
            _ => Self::BothCtrls,
        }
    }

    pub fn short_label(self) -> &'static str {
        match self {
            Self::BothCtrls => "Ctrl + Ctrl",
            Self::BothAlts => "Alt + Alt",
            Self::DoubleRightAlt => "Alt Der ×2",
            Self::HoldRightAlt => "Mantener Alt Der",
            Self::CtrlAltSpace => "Ctrl+Alt+Espacio",
        }
    }

    pub fn is_push_to_talk(self) -> bool {
        matches!(self, Self::HoldRightAlt)
    }
}

/// Estilo visual de la cápsula flotante (equivalente exacto a la versión macOS).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum HudAppearance {
    /// Vidrio esmerilado (`src/glass.rs` en Dockito) con borde especular.
    Glass,
    /// Grafito titanio mate anodizado.
    Dark,
    /// Porcelana cálida clara con barras grafito.
    Light,
}

impl HudAppearance {
    pub fn as_key(self) -> &'static str {
        match self {
            Self::Glass => "glass",
            Self::Dark => "dark",
            Self::Light => "light",
        }
    }

    pub fn from_key(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "dark" | "oscuro" => Self::Dark,
            "light" | "claro" => Self::Light,
            _ => Self::Glass,
        }
    }
}

/// Posición preferida del HUD en pantalla (o integrado en el notch de Dockito).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum HudPosition {
    /// Abajo centrado sobre el dock.
    BottomCenter,
    /// Arriba centrado (o integrado directamente en el notch superior de Dockito).
    TopNotch,
    /// Sigue suavemente al cursor (pausa al pasar encima de la píldora).
    FollowCursor,
    /// Posición guardada tras arrastrar manualmente.
    Custom,
}

impl HudPosition {
    pub fn as_key(self) -> &'static str {
        match self {
            Self::BottomCenter => "bottom",
            Self::TopNotch => "top_notch",
            Self::FollowCursor => "follow_cursor",
            Self::Custom => "custom",
        }
    }

    pub fn from_key(s: &str) -> Self {
        match s.trim().to_ascii_lowercase().as_str() {
            "top_notch" | "top" | "notch" => Self::TopNotch,
            "follow_cursor" | "cursor" => Self::FollowCursor,
            "custom" => Self::Custom,
            _ => Self::BottomCenter,
        }
    }
}

/// Preferencias completas de dictado, serializables a `clave = valor` sin dependencias extra.
#[derive(Clone, PartialEq, Debug)]
pub struct VoiceConfig {
    /// Código de idioma dentro del pack cargado (`"es"`, `"en"`, `"it"`, `"pt"`).
    pub language: String,
    /// Nombre del pack en el almacén compartido (`"en-es-it-pt"` por defecto).
    pub model_pack: String,
    /// Activador global de teclado.
    pub trigger: VoiceTrigger,
    /// Diccionario personal para Context Biasing (máx. 32 términos activos).
    pub personal_dictionary: Vec<String>,
    /// Bono de Context Biasing (`0.0` usa el valor óptimo de TinyASR ~1.3–1.5).
    pub context_score: f32,
    /// Ancho de beam (`4` = alta precisión, `1` = greedy más veloz).
    pub beam_width: usize,
    /// Número de hilos de inferencia (`0` = automático, máx. 4 núcleos físicos).
    pub threads: usize,
    /// Añadir espacio al final al insertar.
    pub append_trailing_space: bool,
    /// Reproducir micro-sonidos sintetizados en memoria al iniciar, insertar y cancelar.
    pub play_sounds: bool,
    /// Leer título de ventana y hasta 500 caracteres previos vía UI Automation (saltando contraseñas).
    pub use_live_window_context: bool,
    /// Evitar micrófono Bluetooth Hands-Free (HFP) en modo automático.
    pub avoid_bluetooth_mic: bool,
    /// ID explícito de dispositivo WASAPI (`None` = automático).
    pub preferred_mic_id: Option<String>,
    /// Rotación segura de sesión en pausas (protección contra crecimiento de RAM en sesiones largas).
    pub max_session_secs: f64,
    /// Liberar modelos de RAM tras estos segundos de inactividad (`0` = nunca; `300` = 5 min).
    pub idle_unload_secs: u64,
    /// Tema visual del HUD.
    pub appearance: HudAppearance,
    /// Posición en pantalla.
    pub hud_position: HudPosition,
    /// Coordenadas normalizadas `[0, 1]` si `hud_position == Custom`.
    pub custom_hud_pos: Option<(f32, f32)>,
    /// Mini-píldora compacta (solo 6 barras + cronómetro + botón enviar).
    pub compact_hud: bool,
}

impl Default for VoiceConfig {
    fn default() -> Self {
        Self {
            language: "es".into(),
            model_pack: "en-es-it-pt".into(),
            trigger: VoiceTrigger::BothCtrls,
            personal_dictionary: default_dictionary(),
            context_score: 0.0,
            beam_width: 4,
            threads: 0,
            append_trailing_space: false,
            play_sounds: true,
            use_live_window_context: true,
            avoid_bluetooth_mic: true,
            preferred_mic_id: None,
            max_session_secs: 150.0,
            idle_unload_secs: 300,
            appearance: HudAppearance::Glass,
            hud_position: HudPosition::BottomCenter,
            custom_hud_pos: None,
            compact_hud: false,
        }
    }
}

pub fn default_dictionary() -> Vec<String> {
    [
        "Dockito",
        "My-Voice",
        "TinyASR",
        "MandaLemon",
        "Windows",
        "Rust",
        "GitHub",
        "WhatsApp",
        "FFmpeg",
        "Bun",
    ]
    .into_iter()
    .map(String::from)
    .collect()
}

impl VoiceConfig {
    /// Parsea líneas `clave = valor` (mismo formato que `src/config.rs` de Dockito).
    /// Las claves desconocidas se ignoran silenciosamente para compatibilidad futura.
    pub fn parse_kv(text: &str) -> Self {
        let mut cfg = Self::default();
        let mut custom_x: Option<f32> = None;
        let mut custom_y: Option<f32> = None;

        for raw_line in text.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let Some((k, v)) = line.split_once('=') else {
                continue;
            };
            let k = k.trim();
            let v = v.trim();
            match k {
                "voice_language" => if !v.is_empty() { cfg.language = v.to_string(); },
                "voice_model_pack" => if !v.is_empty() { cfg.model_pack = v.to_string(); },
                "voice_trigger" => cfg.trigger = VoiceTrigger::from_key(v),
                "voice_dictionary" => {
                    cfg.personal_dictionary = v
                        .split(',')
                        .map(|s| s.trim())
                        .filter(|s| !s.is_empty())
                        .map(String::from)
                        .collect();
                }
                "voice_beam" => if let Ok(n) = v.parse::<usize>() { cfg.beam_width = n.clamp(1, 8); },
                "voice_threads" => if let Ok(n) = v.parse::<usize>() { cfg.threads = n.min(16); },
                "voice_trailing_space" => cfg.append_trailing_space = parse_bool(v),
                "voice_sounds" => cfg.play_sounds = parse_bool(v),
                "voice_live_context" => cfg.use_live_window_context = parse_bool(v),
                "voice_avoid_bt_mic" => cfg.avoid_bluetooth_mic = parse_bool(v),
                "voice_mic_id" => cfg.preferred_mic_id = (!v.is_empty()).then(|| v.to_string()),
                "voice_idle_unload_secs" => if let Ok(n) = v.parse::<u64>() { cfg.idle_unload_secs = n; },
                "voice_appearance" => cfg.appearance = HudAppearance::from_key(v),
                "voice_hud_position" => cfg.hud_position = HudPosition::from_key(v),
                "voice_hud_x" => custom_x = v.parse::<f32>().ok().map(|x| x.clamp(0.0, 1.0)),
                "voice_hud_y" => custom_y = v.parse::<f32>().ok().map(|y| y.clamp(0.0, 1.0)),
                "voice_compact_hud" => cfg.compact_hud = parse_bool(v),
                _ => {}
            }
        }
        if let (Some(x), Some(y)) = (custom_x, custom_y) {
            cfg.custom_hud_pos = Some((x, y));
        }
        cfg
    }

    /// Serializa a formato `clave = valor` con prefijo `voice_` para embeberlo directo en el archivo de Dockito.
    pub fn to_kv(&self) -> String {
        let mut out = String::with_capacity(512);
        out.push_str(&format!("voice_language = {}\n", self.language));
        out.push_str(&format!("voice_model_pack = {}\n", self.model_pack));
        out.push_str(&format!("voice_trigger = {}\n", self.trigger.as_key()));
        out.push_str(&format!("voice_dictionary = {}\n", self.personal_dictionary.join(", ")));
        out.push_str(&format!("voice_beam = {}\n", self.beam_width));
        out.push_str(&format!("voice_threads = {}\n", self.threads));
        out.push_str(&format!("voice_trailing_space = {}\n", self.append_trailing_space));
        out.push_str(&format!("voice_sounds = {}\n", self.play_sounds));
        out.push_str(&format!("voice_live_context = {}\n", self.use_live_window_context));
        out.push_str(&format!("voice_avoid_bt_mic = {}\n", self.avoid_bluetooth_mic));
        if let Some(ref mic) = self.preferred_mic_id {
            out.push_str(&format!("voice_mic_id = {mic}\n"));
        }
        out.push_str(&format!("voice_idle_unload_secs = {}\n", self.idle_unload_secs));
        out.push_str(&format!("voice_appearance = {}\n", self.appearance.as_key()));
        out.push_str(&format!("voice_hud_position = {}\n", self.hud_position.as_key()));
        if let Some((x, y)) = self.custom_hud_pos {
            out.push_str(&format!("voice_hud_x = {x:.4}\n"));
            out.push_str(&format!("voice_hud_y = {y:.4}\n"));
        }
        out.push_str(&format!("voice_compact_hud = {}\n", self.compact_hud));
        out
    }
}

fn parse_bool(v: &str) -> bool {
    matches!(v.to_ascii_lowercase().as_str(), "1" | "true" | "si" | "sí" | "yes" | "on")
}
