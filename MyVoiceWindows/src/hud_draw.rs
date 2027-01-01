//! Renderizador puro en CPU (BGRA premultiplicado `0xAARRGGBB`, sin Win32)
//! compatible 1:1 con `src/draw.rs` y `src/glass.rs` de Dockito.
//!
//! Permite pintar las 6 barras duales animadas (3 bermellón + 3 plata/grafito),
//! la cápsula (Glass / Oscuro / Claro) y el botón circular `↑` directamente sobre
//! un `Pane` o el notch superior (`src/dock/top.rs`) de Dockito.

use crate::config::HudAppearance;

/// Colores oficiales de My-Voice en formato `0xRRGGBB`.
pub mod palette {
    pub const VERMILION: u32 = 0xE84A27;
    pub const VERMILION_BRIGHT: u32 = 0xFB6F4A;
    pub const WARM_AMBER: u32 = 0xF3A636;
    pub const WARM_PORCELAIN: u32 = 0xF4F2ED;
    pub const BRUSHED_SILVER: u32 = 0xDEDBD4;
    pub const TITANIUM_BG: u32 = 0x16171B;
    pub const TITANIUM_INK: u32 = 0x141518;
    pub const LIGHT_PORCELAIN_BG: u32 = 0xF7F5F0;
}

/// Estado de suavizado para las 6 barras duales a 60 fps.
#[derive(Clone, Debug)]
pub struct WaveformAnimator {
    smoothed_level: f32,
}

impl Default for WaveformAnimator {
    fn default() -> Self {
        Self::new()
    }
}

impl WaveformAnimator {
    /// Silueta exacta de la referencia (3 barras bermellón + 3 barras plata/grafito).
    pub const BASE_WEIGHTS: [f32; 6] = [0.30, 0.62, 1.00, 0.56, 0.80, 0.34];
    const HARMONIC_SPEEDS: [f32; 6] = [4.6, 6.1, 5.3, 6.7, 5.0, 4.3];
    const PHASE_OFFSETS: [f32; 6] = [0.0, 0.95, 1.90, 2.85, 3.80, 4.75];

    pub fn new() -> Self {
        Self { smoothed_level: 0.0 }
    }

    pub fn reset(&mut self) {
        self.smoothed_level = 0.0;
    }

    /// Ataque rápido (0.68) al subir la voz y caída suave (0.28) al callar.
    pub fn ingest_level(&mut self, raw: f32) {
        let target = raw.clamp(0.0, 1.0);
        let alpha = if target > self.smoothed_level { 0.68 } else { 0.28 };
        self.smoothed_level += (target - self.smoothed_level) * alpha;
    }

    pub fn smoothed_level(&self) -> f32 {
        self.smoothed_level
    }

    /// Calcula las 6 alturas normalizadas en `[0.16, 1.0]` para el instante `t_secs`.
    pub fn bar_fractions(&self, t_secs: f32, processing: bool) -> [f32; 6] {
        let mut out = [0.2; 6];
        for i in 0..6 {
            let w = Self::BASE_WEIGHTS[i];
            if processing {
                let scan = 0.5 + 0.5 * (t_secs * 6.5 - (i as f32) * 0.65).sin();
                out[i] = (0.22 + scan * 0.56 * (0.55 + 0.45 * w)).clamp(0.16, 1.0);
            } else {
                let wave = 0.5 + 0.5 * (t_secs * Self::HARMONIC_SPEEDS[i] + Self::PHASE_OFFSETS[i]).sin();
                let sec = 0.5 + 0.5 * (t_secs * Self::HARMONIC_SPEEDS[i] * 0.58 - (i as f32) * 0.7).cos();
                let organic = wave * 0.72 + sec * 0.28;
                let idle = w * (0.28 + 0.14 * organic);
                let boost = self.smoothed_level * (0.58 + 0.42 * organic) * (0.65 + 0.35 * w);
                out[i] = (idle + boost).clamp(0.16, 1.0);
            }
        }
        out
    }
}

/// Dibuja las 6 barras duales (3 bermellón + 3 plata/grafito) centradas en `(cx, cy)`
/// sobre un buffer BGRA premultiplicado (`0xAARRGGBB`, mismo formato que `src/draw.rs` de Dockito).
#[allow(clippy::too_many_arguments)]
pub fn draw_waveform_bgra(
    px: &mut [u32],
    width: i32,
    height: i32,
    cx: f32,
    cy: f32,
    bar_w: f32,
    gap: f32,
    min_h: f32,
    max_h: f32,
    fractions: &[f32; 6],
    appearance: HudAppearance,
) {
    let total_w = 6.0 * bar_w + 5.0 * gap;
    let start_x = cx - total_w * 0.5;

    let right_rgb = match appearance {
        HudAppearance::Glass | HudAppearance::Dark => palette::BRUSHED_SILVER,
        HudAppearance::Light => palette::TITANIUM_INK,
    };

    for (i, &frac) in fractions.iter().enumerate() {
        let h = min_h + frac.clamp(0.0, 1.0) * (max_h - min_h);
        let x0 = start_x + (i as f32) * (bar_w + gap);
        let y0 = cy - h * 0.5;
        let rgb = if i < 3 { palette::VERMILION } else { right_rgb };
        fill_rounded_rect_bgra(px, width, height, x0, y0, bar_w, h, bar_w * 0.5, rgb, 1.0);
    }
}

/// Dibuja un rectángulo con esquinas redondeadas con antialiasing SDF en BGRA premultiplicado.
#[allow(clippy::too_many_arguments)]
pub fn fill_rounded_rect_bgra(
    px: &mut [u32],
    width: i32,
    height: i32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radius: f32,
    rgb: u32,
    alpha: f32,
) {
    if width <= 0 || height <= 0 || w <= 0.0 || h <= 0.0 || alpha <= 0.0 {
        return;
    }
    let r = radius.min(w * 0.5).min(h * 0.5);
    let x_min = (x.floor() as i32 - 1).max(0);
    let x_max = ((x + w).ceil() as i32 + 1).min(width - 1);
    let y_min = (y.floor() as i32 - 1).max(0);
    let y_max = ((y + h).ceil() as i32 + 1).min(height - 1);

    let hx = w * 0.5;
    let hy = h * 0.5;
    let cx = x + hx;
    let cy = y + hy;

    let sr = ((rgb >> 16) & 0xFF) as f32 / 255.0;
    let sg = ((rgb >> 8) & 0xFF) as f32 / 255.0;
    let sb = (rgb & 0xFF) as f32 / 255.0;

    for py in y_min..=y_max {
        let dy = ((py as f32 + 0.5) - cy).abs() - (hy - r);
        for px_i in x_min..=x_max {
            let dx = ((px_i as f32 + 0.5) - cx).abs() - (hx - r);
            let dist = dx.max(0.0).hypot(dy.max(0.0)) + dx.max(dy).min(0.0) - r;
            let cov = (0.5 - dist).clamp(0.0, 1.0) * alpha;
            if cov <= 0.001 {
                continue;
            }
            let idx = (py as usize) * (width as usize) + (px_i as usize);
            if idx < px.len() {
                px[idx] = blend_premul(px[idx], sr, sg, sb, cov);
            }
        }
    }
}

/// Composición Porter-Duff `source-over` sobre píxel BGRA premultiplicado (`0xAARRGGBB`).
#[inline]
fn blend_premul(dst: u32, sr: f32, sg: f32, sb: f32, sa: f32) -> u32 {
    let da = ((dst >> 24) & 0xFF) as f32 / 255.0;
    let dr = ((dst >> 16) & 0xFF) as f32 / 255.0;
    let dg = ((dst >> 8) & 0xFF) as f32 / 255.0;
    let db = (dst & 0xFF) as f32 / 255.0;

    let inv = 1.0 - sa;
    let oa = (sa + da * inv).clamp(0.0, 1.0);
    let or = (sr * sa + dr * inv).clamp(0.0, 1.0);
    let og = (sg * sa + dg * inv).clamp(0.0, 1.0);
    let ob = (sb * sa + db * inv).clamp(0.0, 1.0);

    (((oa * 255.0).round() as u32) << 24)
        | (((or * 255.0).round() as u32) << 16)
        | (((og * 255.0).round() as u32) << 8)
        | ((ob * 255.0).round() as u32)
}
