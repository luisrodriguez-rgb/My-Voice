//! Inserción de texto en el cursor activo de Windows:
//! 1. Respalda el texto previo del portapapeles (con tope de seguridad de 4 MB).
//! 2. Coloca el texto transcrito en el portapapeles UTF-16 (`CF_UNICODETEXT`), marcado para que Windows no lo
//!    guarde en el historial (Win+V) ni lo sincronice con la nube.
//! 3. Detecta protección UIPI (ventana en primer plano elevada como Administrador): si hay UIPI,
//!    deja el texto copiado en el portapapeles y avisa con un toast en lugar de fallar en silencio.
//! 4. Espera a que sueltes `Ctrl`/`Alt`, envía `Ctrl+V` sintético vía `SendInput` y restaura el portapapeles
//!    (o lo vacía si antes no había texto, para no dejar ahí el dictado).

use std::{thread, time::Duration};
use windows::core::{PCWSTR, w};
use windows::Win32::{
    Foundation::*,
    Security::*,
    System::{DataExchange::*, Memory::*, Threading::*},
    UI::Input::KeyboardAndMouse::*,
    UI::WindowsAndMessaging::*,
};

const MAX_SAVED_CLIPBOARD_BYTES: usize = 4 * 1024 * 1024;
const CF_UNICODETEXT_ID: u32 = 13;

/// Formatos con los que Windows permite excluir un contenido del historial y de la nube:
/// <https://learn.microsoft.com/windows/win32/dataxchg/clipboard-formats#cloud-clipboard-and-clipboard-history-formats>
const PRIVATE_FORMATS: [PCWSTR; 3] = [
    w!("ExcludeClipboardContentFromMonitorProcessing"),
    w!("CanIncludeInClipboardHistory"),
    w!("CanUploadToCloudClipboard"),
];

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum DeliveryOutcome {
    Inserted,
    CopiedToClipboard(String),
    Empty,
    Failed(String),
}

pub fn deliver_text_to_cursor(text: &str) -> DeliveryOutcome {
    if text.is_empty() {
        return DeliveryOutcome::Empty;
    }

    let previous_text = read_clipboard_unicode_text();
    if let Err(err) = write_clipboard_unicode_text(text) {
        return DeliveryOutcome::Failed(err);
    }
    // Se toma ya: si copias algo mientras se pega, el número cambia y no se sobrescribe.
    let injected_seq = unsafe { GetClipboardSequenceNumber() };

    if is_foreground_window_elevated_above_us() {
        return DeliveryOutcome::CopiedToClipboard(
            "La ventana activa corre como Administrador (UIPI). Texto copiado: pulsa Ctrl+V.".into(),
        );
    }

    // Esperar brevemente a que el usuario suelte Ctrl/Alt para que no choque con el Ctrl+V sintético.
    for _ in 0..14 {
        let held = unsafe {
            (GetAsyncKeyState(VK_CONTROL.0 as i32) as u16 & 0x8000) != 0
                || (GetAsyncKeyState(VK_MENU.0 as i32) as u16 & 0x8000) != 0
                || (GetAsyncKeyState(VK_SHIFT.0 as i32) as u16 & 0x8000) != 0
        };
        if !held {
            break;
        }
        thread::sleep(Duration::from_millis(25));
    }
    thread::sleep(Duration::from_millis(35));

    send_ctrl_v();

    // Restaurar el texto previo del portapapeles tras 500 ms (tiempo suficiente para apps Electron).
    thread::spawn(move || {
        thread::sleep(Duration::from_millis(500));
        if unsafe { GetClipboardSequenceNumber() } == injected_seq {
            match previous_text {
                Some(prev) => {
                    let _ = write_clipboard_unicode_text(&prev);
                }
                None => clear_clipboard(),
            }
        }
    });

    DeliveryOutcome::Inserted
}

fn send_ctrl_v() {
    let inputs = [
        key_input(VK_CONTROL, KEYBD_EVENT_FLAGS(0)),
        key_input(VK_V, KEYBD_EVENT_FLAGS(0)),
        key_input(VK_V, KEYEVENTF_KEYUP),
        key_input(VK_CONTROL, KEYEVENTF_KEYUP),
    ];
    unsafe {
        let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

fn key_input(vk: VIRTUAL_KEY, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: vk,
                wScan: 0,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

fn read_clipboard_unicode_text() -> Option<String> {
    unsafe {
        if OpenClipboard(None).is_err() {
            return None;
        }
        let result = (|| {
            let handle = GetClipboardData(CF_UNICODETEXT_ID).ok()?;
            let hglobal = HGLOBAL(handle.0);
            let bytes = GlobalSize(hglobal);
            if bytes == 0 || bytes > MAX_SAVED_CLIPBOARD_BYTES {
                return None;
            }
            let ptr = GlobalLock(hglobal) as *const u16;
            if ptr.is_null() {
                return None;
            }
            let max_units = bytes / 2;
            let mut len = 0;
            while len < max_units && *ptr.add(len) != 0 {
                len += 1;
            }
            let text = String::from_utf16_lossy(std::slice::from_raw_parts(ptr, len));
            let _ = GlobalUnlock(hglobal);
            Some(text)
        })();
        let _ = CloseClipboard();
        result
    }
}

fn clear_clipboard() {
    unsafe {
        if OpenClipboard(None).is_ok() {
            let _ = EmptyClipboard();
            let _ = CloseClipboard();
        }
    }
}

fn write_clipboard_unicode_text(text: &str) -> Result<(), String> {
    let wide: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();

    unsafe {
        OpenClipboard(None).map_err(|e| format!("No se pudo abrir el portapapeles: {e}"))?;
        let _ = EmptyClipboard();
        // Las marcas van antes que el texto. Un DWORD 0 significa "no incluir" / "no subir".
        for name in PRIVATE_FORMATS {
            let format = RegisterClipboardFormatW(name);
            if format != 0 {
                let _ = set_clipboard_data(format, &[0u16; 2]);
            }
        }
        let result = set_clipboard_data(CF_UNICODETEXT_ID, &wide);
        let _ = CloseClipboard();
        result
    }
}

/// Copia `units` a memoria global y la entrega al portapapeles, que debe estar abierto.
unsafe fn set_clipboard_data(format: u32, units: &[u16]) -> Result<(), String> {
    unsafe {
        let hmem = GlobalAlloc(GMEM_MOVEABLE, std::mem::size_of_val(units))
            .map_err(|e| format!("GlobalAlloc falló: {e}"))?;
        let dst = GlobalLock(hmem) as *mut u16;
        if dst.is_null() {
            let _ = GlobalFree(Some(hmem));
            return Err("GlobalLock devolvió puntero nulo".into());
        }
        std::ptr::copy_nonoverlapping(units.as_ptr(), dst, units.len());
        let _ = GlobalUnlock(hmem);

        // Si tiene éxito, la memoria pasa a ser de Windows y no hay que liberarla.
        if let Err(e) = SetClipboardData(format, Some(HANDLE(hmem.0))) {
            let _ = GlobalFree(Some(hmem));
            return Err(format!("SetClipboardData falló: {e}"));
        }
        Ok(())
    }
}

/// Detecta si la ventana en primer plano corre con privilegios elevados mientras nosotros no (UIPI).
fn is_foreground_window_elevated_above_us() -> bool {
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.0.is_null() {
            return false;
        }
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        if pid == 0 || pid == GetCurrentProcessId() {
            return false;
        }
        let our_elevated = process_is_elevated(GetCurrentProcess()).unwrap_or(false);
        if our_elevated {
            return false;
        }
        match OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
            Ok(proc_handle) => {
                let target_elevated = process_is_elevated(proc_handle).unwrap_or(false);
                let _ = CloseHandle(proc_handle);
                target_elevated
            }
            // ERROR_ACCESS_DENIED al consultar otro proceso suele indicar que es elevado/protegido.
            Err(_) => true,
        }
    }
}

unsafe fn process_is_elevated(process: HANDLE) -> Option<bool> {
    let mut token = HANDLE::default();
    unsafe { OpenProcessToken(process, TOKEN_QUERY, &mut token).ok()? };
    let mut elev = TOKEN_ELEVATION::default();
    let mut size = 0u32;
    let ok = unsafe {
        GetTokenInformation(
            token,
            TokenElevation,
            Some((&mut elev as *mut TOKEN_ELEVATION).cast()),
            std::mem::size_of::<TOKEN_ELEVATION>() as u32,
            &mut size,
        )
        .is_ok()
    };
    let _ = unsafe { CloseHandle(token) };
    ok.then_some(elev.TokenIsElevated != 0)
}
