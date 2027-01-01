//! Reproductor no bloqueante de micro-sonidos WAV sintetizados en memoria vía `PlaySoundW`.
//! Cero archivos `.wav` en disco y cero latencia perceptible.

use crate::dsp::{SoundCue, synthesize_cue_wav};
use windows::{Win32::Media::Audio::*, core::PCWSTR};

pub struct WinSoundPlayer {
    start_wav: Vec<u8>,
    confirm_wav: Vec<u8>,
    cancel_wav: Vec<u8>,
}

impl Default for WinSoundPlayer {
    fn default() -> Self {
        Self::new()
    }
}

impl WinSoundPlayer {
    pub fn new() -> Self {
        Self {
            start_wav: synthesize_cue_wav(SoundCue::Start),
            confirm_wav: synthesize_cue_wav(SoundCue::Confirm),
            cancel_wav: synthesize_cue_wav(SoundCue::Cancel),
        }
    }

    pub fn play(&self, cue: SoundCue, enabled: bool) {
        if !enabled {
            return;
        }
        let buf = match cue {
            SoundCue::Start => &self.start_wav,
            SoundCue::Confirm => &self.confirm_wav,
            SoundCue::Cancel => &self.cancel_wav,
        };
        unsafe {
            let _ = PlaySoundW(
                PCWSTR(buf.as_ptr().cast()),
                None,
                SND_MEMORY | SND_ASYNC | SND_NODEFAULT,
            );
        }
    }
}
