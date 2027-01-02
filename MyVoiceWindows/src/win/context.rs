//! Lectura segura del contexto de la ventana activa en Windows:
//! - Título de la ventana (`GetWindowTextW`) para Context Biasing automático.
//! - Texto anterior al cursor vía `UI Automation` (`IUIAutomation`), omitiendo siempre
//!   campos de contraseña (`CurrentIsPassword == true`).

use crate::{config::VoiceConfig, text::LiveCaretContext};
use windows::{
    Win32::{
        System::Com::*,
        UI::{Accessibility::*, WindowsAndMessaging::*},
    },
    core::*,
};

/// Captura el contexto para un dictado que empieza. Con `use_live_window_context` desactivado no lee el título
/// y del campo activo solo conserva el último carácter, para decidir el espacio inicial.
pub fn capture_dictation_context(config: &VoiceConfig) -> LiveCaretContext {
    if config.use_live_window_context {
        capture_frontmost_context(500)
    } else {
        LiveCaretContext {
            window_title: None,
            text_before_caret: None,
            char_before_caret: focused_text_before_caret(2).and_then(|s| s.chars().last()),
        }
    }
}

/// Captura el título de la ventana activa y hasta `max_chars` previos al cursor (sin contraseñas).
pub fn capture_frontmost_context(max_chars: usize) -> LiveCaretContext {
    let window_title = foreground_window_title();
    let raw_before = focused_text_before_caret(max_chars);
    let char_before_caret = raw_before.as_ref().and_then(|s| s.chars().last());
    let text_before_caret = raw_before
        .map(|s| s.replace('\n', " ").trim().to_string())
        .filter(|s| !s.is_empty());

    LiveCaretContext {
        window_title,
        text_before_caret,
        char_before_caret,
    }
}

fn foreground_window_title() -> Option<String> {
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.0.is_null() {
            return None;
        }
        let mut buf = [0u16; 256];
        let len = GetWindowTextW(hwnd, &mut buf);
        if len <= 0 {
            return None;
        }
        let title = String::from_utf16_lossy(&buf[..len as usize]).trim().to_string();
        (!title.is_empty()).then_some(title)
    }
}

fn focused_text_before_caret(max_chars: usize) -> Option<String> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER).ok()?;
        let elem = uia.GetFocusedElement().ok()?;

        // Nunca leer campos de contraseña.
        if elem.CurrentIsPassword().map(|b| b.as_bool()).unwrap_or(false) {
            return None;
        }

        // Intentar IUIAutomationValuePattern (cajas de texto estándar, navegadores, chat inputs).
        if let Ok(pattern_unk) = elem.GetCurrentPattern(UIA_ValuePatternId)
            && let Ok(val_pat) = pattern_unk.cast::<IUIAutomationValuePattern>()
            && let Ok(bstr) = val_pat.CurrentValue()
        {
            let full = bstr.to_string();
            if !full.is_empty() {
                let chars: Vec<char> = full.chars().collect();
                let start = chars.len().saturating_sub(max_chars);
                return Some(chars[start..].iter().collect());
            }
        }
        None
    }
}
