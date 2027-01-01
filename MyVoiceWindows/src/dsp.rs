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
///
/// Interpola con un filtro *windowed-sinc* que elimina lo que está por encima de 8 kHz; sin él, las eses y el
/// ruido agudo se reflejan dentro de la voz. El resultado no depende de cómo se divida el audio en bloques.
pub struct Resampler16k {
    channels: usize,
    /// Un filtro por cada posición fraccionaria posible; `None` si la entrada ya está a 16 kHz.
    filters: Option<PolyphaseFilters>,
    /// Muestras mono que todavía necesita alguna salida futura.
    history: Vec<f32>,
    /// Posición de la próxima salida dentro de `history`, en unidades de `1 / phases` de muestra.
    position: usize,
    hpf: HighPass80Hz,
}

struct PolyphaseFilters {
    taps: usize,
    phases: usize,
    step: usize,
    coefficients: Vec<f32>,
}

impl PolyphaseFilters {
    fn new(src_rate: u32) -> Self {
        let divisor = gcd(src_rate, TARGET_SAMPLE_RATE);
        let phases = (TARGET_SAMPLE_RATE / divisor) as usize;
        let step = (src_rate / divisor) as usize;

        // Corte en el 45 % de la frecuencia menor, con 24 cruces por cero a cada lado.
        let cutoff = 0.45 * src_rate.min(TARGET_SAMPLE_RATE) as f64 / src_rate as f64;
        let half = (12.0 / cutoff).ceil() as usize;
        let taps = half * 2;
        let mut coefficients = Vec::with_capacity(phases * taps);
        for phase in 0..phases {
            let center = (half - 1) as f64 + phase as f64 / phases as f64;
            let filter: Vec<f64> = (0..taps)
                .map(|i| {
                    let x = i as f64 - center;
                    let sinc = if x.abs() < 1e-9 {
                        2.0 * cutoff
                    } else {
                        (2.0 * PI * cutoff * x).sin() / (PI * x)
                    };
                    let w = (x / half as f64).clamp(-1.0, 1.0);
                    sinc * (0.42 + 0.5 * (PI * w).cos() + 0.08 * (2.0 * PI * w).cos())
                })
                .collect();
            let gain: f64 = filter.iter().sum();
            coefficients.extend(filter.iter().map(|c| (c / gain) as f32));
        }
        Self { taps, phases, step, coefficients }
    }

    /// Muestras de relleno que alinean la primera salida con la primera entrada.
    fn lead(&self) -> usize {
        self.taps / 2 - 1
    }
}

fn gcd(a: u32, b: u32) -> u32 {
    if b == 0 { a } else { gcd(b, a % b) }
}

impl Resampler16k {
    pub fn new(src_rate: u32, channels: u16) -> Self {
        let rate = src_rate.max(8_000);
        let mut resampler = Self {
            channels: channels.max(1) as usize,
            filters: (rate != TARGET_SAMPLE_RATE).then(|| PolyphaseFilters::new(rate)),
            history: Vec::new(),
            position: 0,
            hpf: HighPass80Hz::new(),
        };
        resampler.reset();
        resampler
    }

    pub fn reset(&mut self) {
        self.history.clear();
        self.history.resize(self.filters.as_ref().map_or(0, PolyphaseFilters::lead), 0.0);
        self.position = 0;
        self.hpf.reset();
    }

    /// Entrega el último milisegundo, que el filtro retiene a la espera de más audio. Llamar una vez al final.
    pub fn flush(&mut self) -> Vec<f32> {
        let Some(filters) = &self.filters else { return Vec::new() };
        let padding = vec![0.0; filters.taps - filters.lead() - 1];
        self.resample_mono(&padding)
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
        let mut out = if let Some(f) = &self.filters {
            self.history.extend_from_slice(mono);
            let mut out = Vec::with_capacity(mono.len() * f.phases / f.step + 1);
            while self.position / f.phases + f.taps <= self.history.len() {
                let start = self.position / f.phases;
                let phase = self.position % f.phases;
                let filter = &f.coefficients[phase * f.taps..(phase + 1) * f.taps];
                let window = &self.history[start..start + f.taps];
                out.push(window.iter().zip(filter).map(|(s, c)| s * c).sum());
                self.position += f.step;
            }
            let consumed = (self.position / f.phases).min(self.history.len());
            self.history.drain(..consumed);
            self.position -= consumed * f.phases;
            out
        } else {
            mono.to_vec()
        };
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

#[cfg(test)]
mod tests {
    use super::*;

    /// Ganancia en dB de un tono puro tras convertirlo a 16 kHz.
    fn tone_gain_db(src_rate: u32, freq: f64) -> f64 {
        let input: Vec<f32> = (0..src_rate)
            .map(|i| (2.0 * PI * freq * i as f64 / src_rate as f64).sin() as f32 * 0.5)
            .collect();
        let out = Resampler16k::new(src_rate, 1).push_interleaved_f32(&input);
        let middle = &out[2_000..out.len() - 2_000];
        let rms = (middle.iter().map(|s| (*s as f64).powi(2)).sum::<f64>() / middle.len() as f64).sqrt();
        20.0 * (rms / (0.5 / 2f64.sqrt())).log10()
    }

    #[test]
    fn resampler_keeps_speech_and_removes_what_would_alias() {
        for rate in [44_100, 48_000, 96_000] {
            for freq in [300.0, 1_000.0, 3_000.0, 6_000.0] {
                let gain = tone_gain_db(rate, freq);
                assert!(gain.abs() < 0.5, "{rate} Hz: {freq} Hz cambia {gain:.1} dB");
            }
            for freq in [8_500.0, 10_000.0, 13_000.0, 15_000.0] {
                let gain = tone_gain_db(rate, freq);
                assert!(gain < -60.0, "{rate} Hz: {freq} Hz se cuela a {gain:.1} dB");
            }
        }
    }

    #[test]
    fn resampler_output_does_not_depend_on_block_size() {
        for rate in [8_000, 16_000, 44_100, 48_000] {
            let input: Vec<f32> = (0..rate).map(|i| ((i * i) as f32 * 0.001).sin() * 0.3).collect();
            let mut whole = Resampler16k::new(rate, 1);
            let mut expected = whole.push_interleaved_f32(&input);
            expected.extend(whole.flush());

            let mut split = Resampler16k::new(rate, 1);
            let mut actual = Vec::new();
            for block in input.chunks(441) {
                actual.extend(split.push_interleaved_f32(block));
            }
            actual.extend(split.flush());

            assert_eq!(actual, expected, "{rate} Hz");
            assert!(actual.len().abs_diff(16_000) <= 1, "{rate} Hz: {} muestras", actual.len());
        }
    }
}
