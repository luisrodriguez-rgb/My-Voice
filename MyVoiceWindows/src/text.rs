//! Lógica pura de texto: unión de palabras, espaciado inteligente al cursor,
//! combinación de Context Biasing e historial reciente de los últimos 10 dictados.

use tinyasr::Word;

/// Contexto capturado de la ventana activa de Windows vía UI Automation (sin contraseñas).
#[derive(Clone, Default, PartialEq, Eq, Debug)]
pub struct LiveCaretContext {
    /// Título de la ventana activa (p. ej. `"Dockito — main.rs"` o `"WhatsApp"`).
    pub window_title: Option<String>,
    /// Hasta 500 caracteres inmediatamente anteriores al cursor (si el campo no es contraseña).
    pub text_before_caret: Option<String>,
    /// Carácter exacto justo antes del cursor para decidir si agregar espacio inicial.
    pub char_before_caret: Option<char>,
}

/// Une palabras de `tinyasr` respetando el flag `join`, puntuación y saltos de párrafo,
/// y repara frases pegadas (`"situación.Buscará"` -> `"situación. Buscará"`).
pub fn join_words(words: &[Word]) -> String {
    let mut out = String::new();
    for w in words {
        let t = w.text.as_str();
        if t.is_empty() {
            continue;
        }
        if t.chars().all(|c| c == '\n') {
            out.push_str(t);
            continue;
        }

        let is_closing_punct = t
            .chars()
            .next()
            .is_some_and(|c| matches!(c, '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']' | '%' | '…'));

        let needs_space = !out.is_empty()
            && !w.join
            && !is_closing_punct
            && !out.ends_with(|c: char| c.is_whitespace() || matches!(c, '(' | '[' | '¿' | '¡'));

        if needs_space {
            out.push(' ');
        }
        out.push_str(t);
    }

    repair_glued_sentences(out.trim())
}

/// Inserta un espacio entre `.`/`?`/`!` y una letra mayúscula pegada, sin tocar siglas o decimales (`v0.55`, `U.S.`).
fn repair_glued_sentences(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len() + 8);
    for (i, &c) in chars.iter().enumerate() {
        out.push(c);
        if matches!(c, '.' | '!' | '?') && i + 1 < chars.len() {
            let next = chars[i + 1];
            let prev = if i > 0 { Some(chars[i - 1]) } else { None };
            let next_after = chars.get(i + 2).copied();
            // Evitar romper abreviaturas como "U.S." o extensiones como "main.Rs"
            let looks_like_abbrev = prev.is_some_and(|p| p.is_uppercase()) && next_after == Some('.');
            if next.is_uppercase() && !looks_like_abbrev && prev.is_some_and(|p| p.is_alphabetic()) {
                out.push(' ');
            }
        }
    }
    out
}

/// Agrega un espacio inicial solo si el carácter justo antes del cursor es alfanumérico o cierre de frase,
/// evitando texto pegado (`"TRANSCRIBE"` + `"Esto"` -> `"TRANSCRIBE Esto"`).
pub fn apply_leading_space(text: &str, char_before_caret: Option<char>) -> String {
    if text.is_empty() {
        return String::new();
    }
    let Some(prev) = char_before_caret else {
        return text.to_string();
    };
    if prev.is_whitespace() || matches!(prev, '(' | '[' | '{' | '"' | '\'' | '¿' | '¡' | '/' | '-') {
        return text.to_string();
    }
    if text
        .chars()
        .next()
        .is_some_and(|c| c.is_whitespace() || matches!(c, '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']'))
    {
        return text.to_string();
    }
    let mut spaced = String::with_capacity(text.len() + 1);
    spaced.push(' ');
    spaced.push_str(text);
    spaced
}

/// Construye las fuentes ponderadas `(texto, peso)` para `tinyasr::Session::set_context`.
/// Prioridad: 1) Diccionario personal (`2.0`), 2) Título de ventana (`1.5`), 3) Texto previo al cursor (`1.0`).
pub fn build_context_sources(
    dictionary: &[String],
    live: Option<&LiveCaretContext>,
    use_live_context: bool,
) -> Vec<(String, f32)> {
    let mut sources = Vec::with_capacity(3);

    let dict_joined: String = dictionary
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .take(32)
        .collect::<Vec<_>>()
        .join(", ");

    if !dict_joined.is_empty() {
        sources.push((dict_joined, 2.0));
    }

    if use_live_context && let Some(ctx) = live {
        if let Some(ref title) = ctx.window_title {
            let trimmed = title.trim();
            if !trimmed.is_empty() {
                sources.push((trimmed.to_string(), 1.5));
            }
        }
        if let Some(ref before) = ctx.text_before_caret {
            let trimmed = before.trim();
            if !trimmed.is_empty() {
                sources.push((trimmed.to_string(), 1.0));
            }
        }
    }

    sources
}

/// Historial circular deduplicado de los últimos `N` dictados (en memoria; sin telemetría ni nube).
#[derive(Clone, Debug)]
pub struct VoiceHistory {
    max_items: usize,
    items: Vec<String>,
}

impl VoiceHistory {
    pub fn new(max_items: usize) -> Self {
        Self {
            max_items: max_items.max(1),
            items: Vec::new(),
        }
    }

    pub fn record(&mut self, text: &str) {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return;
        }
        self.items.retain(|existing| existing != trimmed);
        self.items.insert(0, trimmed.to_string());
        if self.items.len() > self.max_items {
            self.items.truncate(self.max_items);
        }
    }

    pub fn items(&self) -> &[String] {
        &self.items
    }

    pub fn clear(&mut self) {
        self.items.clear();
    }
}
