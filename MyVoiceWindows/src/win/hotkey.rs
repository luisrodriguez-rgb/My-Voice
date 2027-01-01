//! Hook global de teclado Win32 (`SetWindowsHookExW(WH_KEYBOARD_LL)`) con soporte para:
//! - `Ctrl Izq + Ctrl Der` (`BothCtrls`, defecto sin choque con menú Inicio)
//! - `Alt Izq + Alt Der` (`BothAlts`)
//! - Doble toque `Alt Der` (`DoubleRightAlt`)
//! - Push-to-Talk manteniendo `Alt Der` (`HoldRightAlt`)
//! - `Ctrl + Alt + Espacio` (`CtrlAltSpace`)
//! - `Esc` para cancelar mientras graba, y autorecuperación tras `0.45 s` si se usó `Ctrl+C`.

use crate::config::VoiceTrigger;
use std::{
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU32, Ordering},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use windows::Win32::{
    Foundation::*,
    System::Threading::GetCurrentThreadId,
    UI::Input::KeyboardAndMouse::*,
    UI::WindowsAndMessaging::*,
};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum HotkeyAction {
    Toggle,
    HoldStart,
    HoldEnd,
    Cancel,
}

struct HookState {
    trigger: VoiceTrigger,
    recording: bool,
    left_ctrl: bool,
    right_ctrl: bool,
    left_alt: bool,
    right_alt: bool,
    chord_latched: bool,
    chord_clean: bool,
    last_intervening_key: Instant,
    right_alt_down_at: Option<Instant>,
    last_right_alt_tap_up: Option<Instant>,
    hold_started: bool,
    callback: Arc<dyn Fn(HotkeyAction) + Send + Sync>,
}

static GLOBAL_HOOK_STATE: OnceLock<Mutex<Option<HookState>>> = OnceLock::new();

pub struct HotkeyHookHandle {
    thread_id: Arc<AtomicU32>,
    alive: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl HotkeyHookHandle {
    pub fn set_trigger(&self, trigger: VoiceTrigger) {
        if let Some(lock) = GLOBAL_HOOK_STATE.get()
            && let Ok(mut guard) = lock.lock()
            && let Some(st) = guard.as_mut()
        {
            st.trigger = trigger;
            st.chord_latched = false;
            st.hold_started = false;
        }
    }

    pub fn set_recording(&self, recording: bool) {
        if let Some(lock) = GLOBAL_HOOK_STATE.get()
            && let Ok(mut guard) = lock.lock()
            && let Some(st) = guard.as_mut()
        {
            st.recording = recording;
        }
    }
}

impl Drop for HotkeyHookHandle {
    fn drop(&mut self) {
        self.alive.store(false, Ordering::SeqCst);
        let tid = self.thread_id.load(Ordering::SeqCst);
        if tid != 0 {
            unsafe {
                let _ = PostThreadMessageW(tid, WM_QUIT, WPARAM(0), LPARAM(0));
            }
        }
        if let Some(h) = self.worker.take() {
            let _ = h.join();
        }
        if let Some(lock) = GLOBAL_HOOK_STATE.get()
            && let Ok(mut guard) = lock.lock()
        {
            *guard = None;
        }
    }
}

/// Instala el hook global de teclado en un hilo dedicado con su propio bucle de mensajes Win32.
pub fn install_global_hook(
    trigger: VoiceTrigger,
    callback: Arc<dyn Fn(HotkeyAction) + Send + Sync>,
) -> HotkeyHookHandle {
    let lock = GLOBAL_HOOK_STATE.get_or_init(|| Mutex::new(None));
    if let Ok(mut guard) = lock.lock() {
        *guard = Some(HookState {
            trigger,
            recording: false,
            left_ctrl: false,
            right_ctrl: false,
            left_alt: false,
            right_alt: false,
            chord_latched: false,
            chord_clean: true,
            last_intervening_key: Instant::now() - Duration::from_secs(5),
            right_alt_down_at: None,
            last_right_alt_tap_up: None,
            hold_started: false,
            callback,
        });
    }

    let thread_id = Arc::new(AtomicU32::new(0));
    let alive = Arc::new(AtomicBool::new(true));
    let tid_clone = Arc::clone(&thread_id);
    let alive_clone = Arc::clone(&alive);

    let worker = thread::Builder::new()
        .name("myvoice-hotkey".into())
        .spawn(move || unsafe {
            tid_clone.store(GetCurrentThreadId(), Ordering::SeqCst);
            let Ok(hook) = SetWindowsHookExW(WH_KEYBOARD_LL, Some(ll_keyboard_proc), None, 0) else {
                return;
            };
            let mut msg = MSG::default();
            while alive_clone.load(Ordering::Relaxed) && GetMessageW(&mut msg, None, 0, 0).as_bool()
            {
                let _ = TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            let _ = UnhookWindowsHookEx(hook);
        })
        .ok();

    HotkeyHookHandle {
        thread_id,
        alive,
        worker,
    }
}

unsafe extern "system" fn ll_keyboard_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let kb = unsafe { *(lparam.0 as *const KBDLLHOOKSTRUCT) };
        // Ignorar eventos inyectados por nuestro propio SendInput (Ctrl+V).
        let injected = (kb.flags.0 & LLKHF_INJECTED.0) != 0;
        if !injected {
            let is_down = matches!(wparam.0 as u32, WM_KEYDOWN | WM_SYSKEYDOWN);
            let is_up = matches!(wparam.0 as u32, WM_KEYUP | WM_SYSKEYUP);
            let vk = VIRTUAL_KEY(kb.vkCode as u16);

            let action: Option<(Arc<dyn Fn(HotkeyAction) + Send + Sync>, HotkeyAction)> =
                GLOBAL_HOOK_STATE.get().and_then(|lock| {
                    let mut guard = lock.lock().ok()?;
                    let st = guard.as_mut()?;
                    let act = process_key_event(st, vk, is_down, is_up)?;
                    Some((Arc::clone(&st.callback), act))
                });

            if let Some((cb, act)) = action {
                cb(act);
            }
        }
    }
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

fn process_key_event(
    st: &mut HookState,
    vk: VIRTUAL_KEY,
    is_down: bool,
    is_up: bool,
) -> Option<HotkeyAction> {
    if !st.chord_clean && st.last_intervening_key.elapsed() > Duration::from_millis(450) {
        st.chord_clean = true;
    }

    if is_down && vk == VK_ESCAPE && st.recording {
        st.hold_started = false;
        return Some(HotkeyAction::Cancel);
    }

    match vk {
        VK_LCONTROL => st.left_ctrl = is_down,
        VK_RCONTROL => st.right_ctrl = is_down,
        VK_LMENU => st.left_alt = is_down,
        VK_RMENU => st.right_alt = is_down,
        _ => {
            if is_down {
                if st.trigger == VoiceTrigger::CtrlAltSpace
                    && vk == VK_SPACE
                    && (st.left_ctrl || st.right_ctrl)
                    && (st.left_alt || st.right_alt)
                {
                    return Some(HotkeyAction::Toggle);
                }
                st.chord_clean = false;
                st.last_intervening_key = Instant::now();
                st.last_right_alt_tap_up = None;
                if st.hold_started {
                    st.hold_started = false;
                    return Some(HotkeyAction::Cancel);
                }
            }
            return None;
        }
    }

    match st.trigger {
        VoiceTrigger::BothCtrls => {
            if !st.left_ctrl && !st.right_ctrl {
                st.chord_latched = false;
                st.chord_clean = true;
            } else if st.left_ctrl && st.right_ctrl && !st.left_alt && !st.right_alt && st.chord_clean {
                if !st.chord_latched {
                    st.chord_latched = true;
                    return Some(HotkeyAction::Toggle);
                }
            }
        }
        VoiceTrigger::BothAlts => {
            if !st.left_alt && !st.right_alt {
                st.chord_latched = false;
                st.chord_clean = true;
            } else if st.left_alt && st.right_alt && !st.left_ctrl && !st.right_ctrl && st.chord_clean {
                if !st.chord_latched {
                    st.chord_latched = true;
                    return Some(HotkeyAction::Toggle);
                }
            }
        }
        VoiceTrigger::DoubleRightAlt => {
            if vk == VK_RMENU {
                if is_down && st.right_alt_down_at.is_none() {
                    st.right_alt_down_at = Some(Instant::now());
                } else if is_up {
                    let down_at = st.right_alt_down_at.take();
                    if let Some(t) = down_at
                        && t.elapsed() < Duration::from_millis(350)
                        && st.chord_clean
                    {
                        let now = Instant::now();
                        if let Some(prev) = st.last_right_alt_tap_up
                            && now.duration_since(prev) < Duration::from_millis(400)
                        {
                            st.last_right_alt_tap_up = None;
                            return Some(HotkeyAction::Toggle);
                        }
                        st.last_right_alt_tap_up = Some(now);
                    }
                }
            }
        }
        VoiceTrigger::HoldRightAlt => {
            if vk == VK_RMENU {
                if is_down && !st.hold_started && !st.left_ctrl && !st.right_ctrl && !st.left_alt {
                    if let Some(t) = st.right_alt_down_at {
                        if t.elapsed() >= Duration::from_millis(180) {
                            st.hold_started = true;
                            return Some(HotkeyAction::HoldStart);
                        }
                    } else {
                        st.right_alt_down_at = Some(Instant::now());
                    }
                } else if is_up {
                    st.right_alt_down_at = None;
                    if st.hold_started {
                        st.hold_started = false;
                        return Some(HotkeyAction::HoldEnd);
                    }
                }
            }
        }
        VoiceTrigger::CtrlAltSpace => {}
    }

    None
}
