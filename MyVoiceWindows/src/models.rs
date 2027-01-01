//! Almacén compartido de modelos TinyASR (~35 MB INT4).
//!
//! En Windows vive en `%LOCALAPPDATA%\TinyASR\models` (nunca dentro de `dockito.exe`)
//! para que `dockito.exe` siga pesando ~4.9 MB y los modelos se descarguen bajo demanda
//! la primera vez que el usuario activa Dictado.

use std::path::{Path, PathBuf};

/// Rutas resueltas de un pack de modelos listo para cargar en `tinyasr::Models`.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct ModelPack {
    pub name: String,
    pub asr_path: PathBuf,
    pub vad_path: PathBuf,
    pub para_path: Option<PathBuf>,
    pub lid_path: Option<PathBuf>,
}

/// Descriptor de descarga bajo demanda (para el asistente de primer uso en Dockito).
#[derive(Clone, Copy, Debug)]
pub struct ModelDownloadSpec {
    pub pack_name: &'static str,
    pub asr_filename: &'static str,
    pub asr_gz_url: &'static str,
    pub vad_filename: &'static str,
    pub vad_url: &'static str,
    pub para_filename: &'static str,
    pub para_url: &'static str,
    pub approx_download_mb: u32,
}

/// Pack recomendado para español / inglés / italiano / portugués (~31 MB comprimido).
pub const PACK_EN_ES_IT_PT: ModelDownloadSpec = ModelDownloadSpec {
    pack_name: "en-es-it-pt",
    asr_filename: "en-es-it-pt.tzf",
    asr_gz_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/main/models/en-es-it-pt.tzf.gz",
    vad_filename: "silero_vad.onnx",
    vad_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/main/models/silero_vad.onnx",
    para_filename: "tinypar.tpar",
    para_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/main/models/tinypar.tpar",
    approx_download_mb: 33,
};

#[derive(Clone, Debug)]
pub struct ModelStore {
    directory: PathBuf,
}

impl ModelStore {
    /// Directorio compartido estándar del sistema:
    /// - Windows: `%LOCALAPPDATA%\TinyASR\models`
    /// - macOS: `~/Library/Application Support/TinyASR/models`
    /// - Linux: `~/.local/share/tinyasr/models`
    pub fn shared() -> Self {
        Self {
            directory: default_shared_directory(),
        }
    }

    pub fn at(directory: impl Into<PathBuf>) -> Self {
        Self {
            directory: directory.into(),
        }
    }

    pub fn directory(&self) -> &Path {
        &self.directory
    }

    /// Verifica si el pack (`en-es-it-pt.tzf` + `silero_vad.onnx`) ya está instalado en disco.
    pub fn is_pack_installed(&self, pack_name: &str) -> bool {
        self.resolve_pack(pack_name).is_ok()
    }

    /// Resuelve las rutas del pack en disco o devuelve un error claro indicando qué falta descargar.
    pub fn resolve_pack(&self, pack_name: &str) -> Result<ModelPack, String> {
        let asr_path = self.directory.join(format!("{pack_name}.tzf"));
        let vad_path = self.directory.join("silero_vad.onnx");
        let para_candidate = self.directory.join("tinypar.tpar");
        let lid_candidate = self.directory.join("tinylid.bin");

        if !asr_path.is_file() {
            return Err(format!(
                "Falta el modelo ASR `{}` en {}. Descárgalo bajo demanda antes de dictar.",
                asr_path.display(),
                self.directory.display()
            ));
        }
        if !vad_path.is_file() {
            return Err(format!(
                "Falta Silero VAD `{}` en {}.",
                vad_path.display(),
                self.directory.display()
            ));
        }

        Ok(ModelPack {
            name: pack_name.to_string(),
            asr_path,
            vad_path,
            para_path: para_candidate.is_file().then_some(para_candidate),
            lid_path: lid_candidate.is_file().then_some(lid_candidate),
        })
    }
}

fn default_shared_directory() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            return PathBuf::from(local).join("TinyASR").join("models");
        }
        PathBuf::from(r"C:\ProgramData\TinyASR\models")
    }
    #[cfg(target_os = "macos")]
    {
        if let Ok(home) = std::env::var("HOME") {
            return PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join("TinyASR")
                .join("models");
        }
        PathBuf::from("/tmp/TinyASR/models")
    }
    #[cfg(all(not(target_os = "windows"), not(target_os = "macos")))]
    {
        if let Ok(home) = std::env::var("HOME") {
            return PathBuf::from(home)
                .join(".local")
                .join("share")
                .join("tinyasr")
                .join("models");
        }
        PathBuf::from("/tmp/tinyasr/models")
    }
}
