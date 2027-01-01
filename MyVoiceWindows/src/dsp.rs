//! DSP puro en Rust (sin Win32): filtro pasa-altos 80 Hz, remuestreo a 16 kHz mono,
//! curva perceptual de volumen para las 6 barras y síntesis de micro-sonidos WAV en memoria.

use std::f64::consts::PI;

/// Frecuencia de muestreo requerida por TinyASR (16 kHz mono `f32` en `[-1, 1]`).
pub const TARGET_SAMPLE_RATE: u32 = 16_000;

/// Filtro pasa-altos de 1.er orden (~80 Hz a 16 kHz, `alpha ≈ 0.969`).
/// Elimina offset DC, zumbido de ventilador/AC y golpes de escritorio sin latencia ni *audio ducking*.
#[derive(Clone, Copy, Default, Debug)]
pub struct HighPass80Hz {
    prev_in: f32,
    prev_out: f32,
}

impl HighPass80Hz {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.prev_in = 0.0;
        self.prev_out = 0.0;
    }

    pub fn process_in_place(&mut self, samples: &mut [f32]) {
        const ALPHA: f32 = 0.969;
        let mut prev_in = self.prev_in;
        let mut prev_out = self.prev_out;
        for s in samples.iter_mut() {
            let x = *s;
            let y = ALPHA * (prev_out + x - prev_in);
            *s = y;
            prev_in = x;
            prev_out = y;
        }
        self.prev_in = prev_in;
        self.prev_out = prev_out;
    }
}

/// Conversor continuo de cualquier formato WASAPI (`src_rate`, N canales) a 16 kHz mono `f32`.
/// Mantiene fase fraccionaria entre bloques para evitar clics en las fronteras de paquetes.
pub struct Resampler16k {
    src_rate: f64,
    channels: usize,
    step: f64,
    phase: f64,
    prev_mono: f32,
    has_prev: bool,
    hpf: HighPass80Hz,
}

impl Resampler16k {
    pub fn new(src_rate: u32, channels: u16) -> Self {
        let sr = (src_rate.max(8_000)) as f64;
        let ch = (channels.max(1)) as usize;
        Self {
            src_rate: sr,
            channels: ch,
            step: sr / (TARGET_SAMPLE_RATE as f64),
            phase: 0.0,
            prev_mono: 0.0,
            has_prev: false,
            hpf: HighPass80Hz::new(),
        }
    }

    pub fn reset(&mut self) {
        self.phase = 0.0;
        self.prev_mono = 0.0;
        self.has_prev = false;
        self.hpf.reset();
    }

    /// Convierte audio intercalado `f32` (`channels` canales) a 16 kHz mono con filtro 80 Hz.
    pub fn push_interleaved_f32(&mut self, interleaved: &[f32]) -> Vec<f32> {
        let frames = interleaved.len() / self.channels;
        if frames == 0 {
            return Vec::new();
        }
        let inv_ch = 1.0 / (self.channels as f32);
        let mut mono = Vec::with_capacity(frames);
        for f in 0..frames {
            let base = f * self.channels;
            let mut sum = 0.0f32;
            for c in 0..self.channels {
                sum += interleaved[base + c];
            }
            mono.push(sum * inv_ch);
        }
        self.resample_mono(&mono)
    }

    /// Convierte audio intercalado `i16` (común en micrófonos USB / Bluetooth HFP) a 16 kHz mono.
    pub fn push_interleaved_i16(&mut self, interleaved: &[i16]) -> Vec<f32> {
        let frames = interleaved.len() / self.channels;
        if frames == 0 {
            return Vec::new();
        }
        let inv = 1.0 / (32768.0 * self.channels as f32);
        let mut mono = Vec::with_capacity(frames);
        for f in 0..frames {
            let base = f * self.channels;
            let mut sum = 0.0f32;
            for c in 0..self.channels {
                sum += interleaved[base + c] as f32;
            }
            mono.push(sum * inv);
        }
        self.resample_mono(&mono)
    }

    fn resample_mono(&mut self, mono: &[f32]) -> Vec<f32> {
        if (self.src_rate - TARGET_SAMPLE_RATE as f64).abs() < 1.0 {
            let mut out = mono.to_vec();
            self.hpf.process_in_place(&mut out);
            return out;
        }

        let estimated = ((mono.len() as f64) / self.step).ceil() as usize + 2;
        let mut out = Vec::with_capacity(estimated);

        let mut pos = self.phase;
        let n = mono.len() as f64;
        while pos < n {
            let idx = pos.floor() as isize;
            let frac = (pos - idx as f64) as f32;
            let s0 = if idx < 0 {
                if self.has_prev { self.prev_mono } else { mono[0] }
            } else {
                mono[idx as usize]
            };
            let s1 = if (idx + 1) < mono.len() as isize {
                mono[(idx + 1) as usize]
            } else {
                mono[mono.len() - 1]
            };
            out.push(s0 + (s1 - s0) * frac);
            pos += self.step;
        }

        self.phase = pos - n;
        self.prev_mono = mono[mono.len() - 1];
        self.has_prev = true;
        self.hpf.process_in_place(&mut out);
        out
    }
}

/// Calcula un nivel perceptual en `[0, 1]` idéntico al usado en macOS para que voz suave y voz alta
/// animen las 6 barras del HUD con dinamismo natural.
pub fn compute_normalized_level(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum_sq: f32 = samples.iter().map(|&s| s * s).sum();
    let rms = (sum_sq / samples.len() as f32).sqrt();
    let floored = (rms - 0.004).max(0.0);
    (floored * 7.5).powf(0.72).min(1.0)
}

/// Micro-sonidos táctiles sintetizados en memoria (cero archivos `.wav` en disco).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum SoundCue {
    /// Tono cálido ascendente al iniciar el dictado (523 Hz -> 784 Hz).
    Start,
    /// Doble toque cristalino al confirmar e insertar texto (659 Hz -> 988 Hz).
    Confirm,
    /// Toque descendente suave al cancelar (415 Hz -> 294 Hz).
    Cancel,
}

/// Genera un buffer WAV PCM 16-bit mono a 44.1 kHz listo para `PlaySoundW(SND_MEMORY | SND_ASYNC)`.
pub fn synthesize_cue_wav(cue: SoundCue) -> Vec<u8> {
    let notes: &[(f64, f64, f64, f64)] = match cue {
        SoundCue::Start => &[(523.25, 0.0, 48.0, 0.14), (783.99, 26.0, 62.0, 0.15)],
        SoundCue::Confirm => &[(659.25, 0.0, 42.0, 0.13), (987.77, 28.0, 70.0, 0.15)],
        SoundCue::Cancel => &[(415.30, 0.0, 36.0, 0.11), (293.66, 20.0, 48.0, 0.10)],
    };
    synthesize_wav(notes)
}

fn synthesize_wav(notes: &[(f64, f64, f64, f64)]) -> Vec<u8> {
    const SR: usize = 44_100;
    let total_ms = notes
        .iter()
        .map(|&(_, start, dur, _)| start + dur)
        .fold(80.0f64, f64::max);
    let frames = ((SR as f64 * (total_ms + 12.0) / 1000.0) as usize).max(1);
    let mut mix = vec![0.0f64; frames];

    for &(freq, start_ms, dur_ms, gain) in notes {
        let start_idx = (SR as f64 * start_ms / 1000.0) as usize;
        let len = (SR as f64 * dur_ms / 1000.0) as usize;
        let attack = ((SR as f64 * 0.004) as usize).max(1);

        for i in 0..len {
            let idx = start_idx + i;
            if idx >= frames {
                break;
            }
            let t = i as f64 / SR as f64;
            let progress = i as f64 / len.max(1) as f64;
            let attack_env = if i < attack { i as f64 / attack as f64 } else { 1.0 };
            let decay_env = (-4.8 * progress).exp() * (1.0 - progress * 0.15);
            let env = attack_env * decay_env;

            let fundamental = (2.0 * PI * freq * t).sin();
            let harmonic = 0.18 * (2.0 * PI * (freq * 2.0) * t).sin();
            mix[idx] += (fundamental + harmonic) * gain * env;
        }
    }

    let data_bytes = (frames * 2) as u32;
    let mut wav = Vec::with_capacity(44 + data_bytes as usize);
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + data_bytes).to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
    wav.extend_from_slice(&1u16.to_le_bytes()); // mono
    wav.extend_from_slice(&(SR as u32).to_le_bytes());
    wav.extend_from_slice(&((SR * 2) as u32).to_le_bytes());
    wav.extend_from_slice(&2u16.to_le_bytes());
    wav.extend_from_slice(&16u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&data_bytes.to_le_bytes());

    for sample in mix {
        let clamped = sample.clamp(-0.98, 0.98);
        let i16_val = (clamped * 32767.0) as i16;
        wav.extend_from_slice(&i16_val.to_le_bytes());
    }
    wav
}
