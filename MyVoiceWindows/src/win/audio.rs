//! Captura de micrófono WASAPI en modo compartido (`IMMDeviceEnumerator` + `IAudioCaptureClient`)
//! con preferencia automática por micrófonos cableados/integrados para evitar que auriculares
//! Bluetooth (AirPods/Sony) caigan a modo Hands-Free (HFP) de baja calidad.

use crate::dsp::{Resampler16k, compute_normalized_level};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::Duration,
};
use windows::{
    Win32::{
        Devices::FunctionDiscovery::PKEY_Device_FriendlyName,
        Media::Audio::*,
        System::Com::*,
        System::Com::StructuredStorage::PropVariantToStringAlloc,
    },
    core::*,
};

#[derive(Clone, Debug)]
pub struct InputDevice {
    pub id: String,
    pub name: String,
    pub is_bluetooth_hfp: bool,
    pub is_default: bool,
}

pub struct AudioCaptureHandle {
    stop: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl AudioCaptureHandle {
    pub fn stop(mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(h) = self.worker.take() {
            let _ = h.join();
        }
    }
}

impl Drop for AudioCaptureHandle {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(h) = self.worker.take() {
            let _ = h.join();
        }
    }
}

/// Lista los micrófonos activos de Windows (equivalente a `MicrophoneCatalog` de macOS).
pub fn list_input_devices() -> Vec<InputDevice> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let Ok(enumerator): Result<IMMDeviceEnumerator> =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
        else {
            return Vec::new();
        };

        let default_id = enumerator
            .GetDefaultAudioEndpoint(eCapture, eConsole)
            .ok()
            .and_then(|d| device_id(&d));

        let Ok(collection) = enumerator.EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE) else {
            return Vec::new();
        };
        let count = collection.GetCount().unwrap_or(0);
        let mut out = Vec::with_capacity(count as usize);

        for i in 0..count {
            let Ok(dev) = collection.Item(i) else { continue };
            let Some(id) = device_id(&dev) else { continue };
            let name = device_friendly_name(&dev).unwrap_or_else(|| "Micrófono".into());
            let lower = name.to_ascii_lowercase();
            let is_bt = lower.contains("hands-free")
                || lower.contains("bluetooth")
                || lower.contains("airpods")
                || lower.contains("headset");
            out.push(InputDevice {
                is_default: default_id.as_deref() == Some(id.as_str()),
                id,
                name,
                is_bluetooth_hfp: is_bt,
            });
        }
        out
    }
}

/// Inicia captura WASAPI en un hilo dedicado y entrega bloques 16 kHz mono `f32` + nivel RMS.
pub fn start_wasapi_capture<F>(
    preferred_id: Option<String>,
    avoid_bluetooth: bool,
    on_chunk: F,
) -> std::result::Result<AudioCaptureHandle, String>
where
    F: Fn(&[f32], f32) + Send + 'static,
{
    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&stop);

    let handle = thread::Builder::new()
        .name("myvoice-wasapi".into())
        .spawn(move || {
            let _ = capture_thread(preferred_id.as_deref(), avoid_bluetooth, &stop_flag, on_chunk);
        })
        .map_err(|e| format!("No se pudo crear el hilo de audio WASAPI: {e}"))?;

    Ok(AudioCaptureHandle {
        stop,
        worker: Some(handle),
    })
}

fn capture_thread<F>(
    preferred_id: Option<&str>,
    avoid_bluetooth: bool,
    stop: &AtomicBool,
    on_chunk: F,
) -> std::result::Result<(), String>
where
    F: Fn(&[f32], f32),
{
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
                .map_err(|e| format!("MMDeviceEnumerator falló: {e}"))?;

        let device = select_endpoint(&enumerator, preferred_id, avoid_bluetooth)?;
        let audio_client: IAudioClient = device
            .Activate(CLSCTX_ALL, None)
            .map_err(|e| format!("IAudioClient::Activate falló: {e}"))?;

        let mix_ptr = audio_client
            .GetMixFormat()
            .map_err(|e| format!("GetMixFormat falló: {e}"))?;
        let mix = *mix_ptr;
        let channels = mix.nChannels;
        let sample_rate = mix.nSamplesPerSec;
        let bits = mix.wBitsPerSample;
        let is_float = is_ieee_float_format(mix_ptr);

        // Buffer compartido de 100 ms (1_000_000 unidades de 100 ns)
        audio_client
            .Initialize(AUDCLNT_SHAREMODE_SHARED, 0, 1_000_000, 0, mix_ptr, None)
            .map_err(|e| format!("IAudioClient::Initialize falló: {e}"))?;
        CoTaskMemFree(Some(mix_ptr.cast()));

        let capture: IAudioCaptureClient = audio_client
            .GetService()
            .map_err(|e| format!("GetService(IAudioCaptureClient) falló: {e}"))?;

        audio_client
            .Start()
            .map_err(|e| format!("IAudioClient::Start falló: {e}"))?;

        let mut resampler = Resampler16k::new(sample_rate, channels);

        loop {
            // Se lee antes de vaciar el búfer: al parar, da una última vuelta y no pierde la última sílaba.
            let stopping = stop.load(Ordering::SeqCst);
            let mut packet_len = capture.GetNextPacketSize().unwrap_or(0);
            if packet_len == 0 {
                if stopping {
                    break;
                }
                thread::sleep(Duration::from_millis(15));
                continue;
            }

            while packet_len > 0 {
                let mut data_ptr = std::ptr::null_mut();
                let mut frames = 0u32;
                let mut flags = 0u32;

                if capture
                    .GetBuffer(&mut data_ptr, &mut frames, &mut flags, None, None)
                    .is_err()
                {
                    break;
                }

                let silent = (flags & (AUDCLNT_BUFFERFLAGS_SILENT.0 as u32)) != 0;
                let total_samples = (frames as usize) * (channels as usize);
                let pcm16k = if silent || data_ptr.is_null() {
                    let zeros = vec![0.0f32; total_samples];
                    resampler.push_interleaved_f32(&zeros)
                } else if is_float && bits == 32 {
                    let slice = std::slice::from_raw_parts(data_ptr as *const f32, total_samples);
                    resampler.push_interleaved_f32(slice)
                } else if bits == 16 {
                    let slice = std::slice::from_raw_parts(data_ptr as *const i16, total_samples);
                    resampler.push_interleaved_i16(slice)
                } else {
                    Vec::new()
                };

                let _ = capture.ReleaseBuffer(frames);

                if !pcm16k.is_empty() {
                    let level = compute_normalized_level(&pcm16k);
                    on_chunk(&pcm16k, level);
                }

                packet_len = capture.GetNextPacketSize().unwrap_or(0);
            }
            if stopping {
                break;
            }
        }

        let _ = audio_client.Stop();
        let tail = resampler.flush();
        if !tail.is_empty() {
            on_chunk(&tail, compute_normalized_level(&tail));
        }
        Ok(())
    }
}

unsafe fn select_endpoint(
    enumerator: &IMMDeviceEnumerator,
    preferred_id: Option<&str>,
    avoid_bluetooth: bool,
) -> std::result::Result<IMMDevice, String> {
    if let Some(id) = preferred_id {
        let wide: Vec<u16> = id.encode_utf16().chain(std::iter::once(0)).collect();
        if let Ok(dev) = unsafe { enumerator.GetDevice(PCWSTR(wide.as_ptr())) } {
            return Ok(dev);
        }
    }

    if avoid_bluetooth {
        let devices = list_input_devices();
        if let Some(non_bt) = devices.iter().find(|d| !d.is_bluetooth_hfp && d.is_default)
            .or_else(|| devices.iter().find(|d| !d.is_bluetooth_hfp))
        {
            let wide: Vec<u16> = non_bt.id.encode_utf16().chain(std::iter::once(0)).collect();
            if let Ok(dev) = unsafe { enumerator.GetDevice(PCWSTR(wide.as_ptr())) } {
                return Ok(dev);
            }
        }
    }

    unsafe {
        enumerator
            .GetDefaultAudioEndpoint(eCapture, eConsole)
            .map_err(|e| format!("No se encontró micrófono activo: {e}"))
    }
}

unsafe fn device_id(dev: &IMMDevice) -> Option<String> {
    let pwstr = unsafe { dev.GetId().ok()? };
    let s = unsafe { pwstr.to_string().ok() };
    unsafe { CoTaskMemFree(Some(pwstr.0.cast())) };
    s
}

unsafe fn device_friendly_name(dev: &IMMDevice) -> Option<String> {
    let store = unsafe { dev.OpenPropertyStore(STGM_READ).ok()? };
    let prop = unsafe { store.GetValue(&PKEY_Device_FriendlyName).ok()? };
    let pwstr = unsafe { PropVariantToStringAlloc(&prop).ok()? };
    let s = unsafe { pwstr.to_string().ok() };
    unsafe { CoTaskMemFree(Some(pwstr.0.cast())) };
    s
}

unsafe fn is_ieee_float_format(ptr: *const WAVEFORMATEX) -> bool {
    const WAVE_FORMAT_IEEE_FLOAT_TAG: u16 = 3;
    const WAVE_FORMAT_EXTENSIBLE_TAG: u16 = 0xFFFE;
    // Standard KSDATAFORMAT_SUBTYPE_IEEE_FLOAT GUID: 00000003-0000-0010-8000-00aa00389b71
    const SUBTYPE_IEEE_FLOAT: GUID = GUID::from_u128(0x00000003_0000_0010_8000_00aa00389b71);
    let wf = unsafe { *ptr };
    if wf.wFormatTag == WAVE_FORMAT_IEEE_FLOAT_TAG {
        return true;
    }
    if wf.wFormatTag == WAVE_FORMAT_EXTENSIBLE_TAG && wf.cbSize >= 22 {
        let ext = unsafe { *(ptr as *const WAVEFORMATEXTENSIBLE) };
        let sub = ext.SubFormat;
        return sub == SUBTYPE_IEEE_FLOAT;
    }
    false
}
