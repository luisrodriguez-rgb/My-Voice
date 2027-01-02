//! Backend nativo de Windows (`#[cfg(windows)]`) usando el mismo crate `windows = "0.62"`
//! que ya usa Dockito: WASAPI, `WH_KEYBOARD_LL`, `SendInput Ctrl+V`, UI Automation y `PlaySoundW`.

pub mod audio;
pub mod context;
pub mod hotkey;
pub mod insert;
pub mod sound;

pub use audio::{AudioCaptureHandle, InputDevice, list_input_devices, start_wasapi_capture};
pub use context::{capture_dictation_context, capture_frontmost_context};
pub use hotkey::{HotkeyAction, HotkeyHookHandle, install_global_hook};
pub use insert::{DeliveryOutcome, deliver_text_to_cursor};
pub use sound::WinSoundPlayer;
