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
///
/// Cada URL apunta a un `.gz` de una versión fija de tinyasr. Después de descomprimirlo, comprueba que el
/// SHA-256 del archivo coincida con el campo `*_sha256` antes de instalarlo.
#[derive(Clone, Copy, Debug)]
pub struct ModelDownloadSpec {
    pub pack_name: &'static str,
    pub asr_filename: &'static str,
    pub asr_gz_url: &'static str,
    pub asr_sha256: &'static str,
    pub vad_filename: &'static str,
    pub vad_gz_url: &'static str,
    pub vad_sha256: &'static str,
    pub para_filename: &'static str,
    pub para_gz_url: &'static str,
    pub para_sha256: &'static str,
    pub approx_download_mb: u32,
}

/// Pack recomendado para español / inglés / italiano / portugués (~31 MB comprimido).
pub const PACK_EN_ES_IT_PT: ModelDownloadSpec = ModelDownloadSpec {
    pack_name: "en-es-it-pt",
    asr_filename: "en-es-it-pt.tzf",
    asr_gz_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/en-es-it-pt.tzf.gz",
    asr_sha256: "93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3",
    vad_filename: "silero_vad.onnx",
    vad_gz_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/silero_vad.onnx.gz",
    vad_sha256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
    para_filename: "tinypar.tpar",
    para_gz_url: "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/tinypar.tpar.gz",
    para_sha256: "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9",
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn downloads_match_the_pinned_engine() {
        let fetch_script = include_str!("../../scripts/fetch_tinyasr.sh");
        let checksums = include_str!("../../scripts/tinyasr_models.sha256");
        let commit = fetch_script
            .lines()
            .find_map(|line| line.strip_prefix("TINYASR_COMMIT=\"")?.strip_suffix('"'))
            .expect("TINYASR_COMMIT");

        let pack = PACK_EN_ES_IT_PT;
        for (name, url, sha256) in [
            (pack.asr_filename, pack.asr_gz_url, pack.asr_sha256),
            (pack.vad_filename, pack.vad_gz_url, pack.vad_sha256),
            (pack.para_filename, pack.para_gz_url, pack.para_sha256),
        ] {
            assert!(url.ends_with(&format!("/{commit}/models/{name}.gz")), "{url}");
            assert!(checksums.lines().any(|line| line == format!("{sha256}  {name}")), "{name}");
        }
    }
}
