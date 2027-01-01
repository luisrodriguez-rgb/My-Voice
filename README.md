<div align="center">

<img src="docs/assets/logo.png" alt="My-Voice Logo" width="118" height="118" />

# My-Voice

**Dictado global en tiempo real y transcripción 100% local para macOS (Apple Silicon).**
Binario nativo de **2.0 MB** + paquete **Swift 6** sobre [TinyASR](https://github.com/dkaraush/tinyasr) (INT4 SIMD en Rust + Apple GCD).
Sin nube. Sin suscripciones. Sin telemetría.

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B_Apple_Silicon-16171A?style=flat-square&logo=apple&logoColor=F4F2ED)](https://github.com/luisrodriguez-rgb/My-Voice)
[![Windows Rust](https://img.shields.io/badge/Windows-myvoice--win_(Dockito)-16171A?style=flat-square&logo=rust&logoColor=C8B89D)](MyVoiceWindows/DOCKITO_INTEGRATION.md)
[![Swift 6](https://img.shields.io/badge/Swift-6_Strict_Concurrency-16171A?style=flat-square&logo=swift&logoColor=E84A27)](https://www.swift.org/)
[![Binario 2.5 MB](https://img.shields.io/badge/MyVoice.app-2.5_MB-E84A27?style=flat-square)](MyVoice/)
[![Modelo 35 MB](https://img.shields.io/badge/Modelo_INT4-35_MB-16171A?style=flat-square)](TinyASRSwift/)
[![Apache-2.0](https://img.shields.io/badge/Licencia-Apache_2.0-16171A?style=flat-square)](LICENSE)

[Instalación rápida](#instalación-rápida) · [Benchmarks reales](#benchmarks-reales-apple-m5) · [Comparativa](#comparativa) · [Atajos y UX](#diseñado-para-dictar-sin-fricción) · [Windows / Dockito](#windows-y-ecosistema-dockito-myvoicewindows) · [SDK Swift 6](#usar-tinyasrswift-en-tus-propias-apps) · [Pruebas](#pruebas-automatizadas)

<br />

<img src="docs/assets/hero-banner.jpg" alt="My-Voice HUD flotante escuchando con doble Command (⌘ + ⌘) y dictado local en tiempo real" width="920" />

</div>

---

## Instalación rápida

Requiere **macOS 13+ (Apple Silicon)**, **Swift 6** (Xcode o Command Line Tools) y **Rust (`cargo`)** solo para la primera compilación de `libtinyasr.a`.

```bash
git clone https://github.com/luisrodriguez-rgb/My-Voice.git && cd My-Voice

# 1. Compilar el XCFramework nativo (SIMD ARM64 + Apple GCD P-cores)
./TinyASRSwift/scripts/build_xcframework.sh

# 2. Instalar los modelos compartidos (~42 MB en ~/Library/Application Support/TinyASR/models)
./TinyASRSwift/scripts/install_shared_models.sh

# 3. Compilar, firmar e instalar /Applications/MyVoice.app
./MyVoice/scripts/bundle_app.sh --install && open /Applications/MyVoice.app
```

> **Primer uso:** abre el ícono de micrófono en la barra de menú → **Preferencias y Diccionario… → Permisos** y habilita **Micrófono** y **Accesibilidad** (para pegar directo donde esté tu cursor). Pulsa **`⌘ + ⌘`** en cualquier app, habla y vuelve a pulsar **`⌘ + ⌘`**.

---

## Benchmarks reales (Apple M5)

Medidos localmente sobre **audios reales de WhatsApp** y un **video MP4 de una clase universitaria completa de 73 minutos (354.6 MB)**, comparando `TinyASRSwift` (4 P-cores vía Apple GCD) contra `Apple SFSpeechRecognizer` en el dispositivo.

<div align="center">
  <img src="docs/assets/benchmark-chart.svg" alt="Benchmark real en Apple M5: My-Voice TinyASRSwift vs Apple SFSpeechRecognizer y stress test de clase MP4 de 73 minutos" width="980" />
</div>

<details>
<summary><strong>Ver tabla completa de mediciones (incluye desglose FFmpeg, RAM y prueba de 354.6 MB)</strong></summary>

### 1. Audios reales de WhatsApp (`TinyASRSwift` vs. `Apple SFSpeechRecognizer`)

| Archivo real | Duración | FFmpeg PCM 16 kHz | Inferencia TinyASR | **Total My-Voice** | Velocidad | Apple `SFSpeech` | Observación de integridad |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Nota `.m4a` (AAC 48 kHz) | 16.70 s | 0.05 s | 0.15 s | **0.20 s** | **113.0× RT** | 0.84 s (**4.2×**) | Ambos completos |
| Audio `.mp3` (48 kHz) | 25.62 s | 0.06 s | 0.32 s | **0.38 s** | **80.5× RT** | 0.84 s (**2.2×**) | TinyASR incluye `¿...?`; Apple perdió primeros 9 s |
| Nota de voz `.opus` | 26.53 s | 0.08 s | 0.33 s | **0.41 s** | **81.2× RT** | 2.90 s (**7.1×**) | TinyASR: 297 chars íntegros; Apple cortó 20 s (81 chars) |
| PTT `.ogg` (Opus 48 kHz) | 42.93 s | 0.10 s | 0.50 s | **0.60 s** | **86.8× RT** | 1.85 s (**3.1×**) | TinyASR: 638 chars + párrafos; Apple perdió la 1.ª mitad |
| Audio largo `.opus` | 3m 28s | 0.40 s | 3.29 s | **3.68 s** | **63.2× RT** | 14.67 s (**4.0×**) | TinyASR: 2,784 chars completos; Apple duplicó y perdió inicio |

### 2. Prueba de estrés en producción (video MP4 de clase completa en MandaLemon + `TinyASRSwift`)

| Métrica | Resultado medido (`/usr/bin/time -l`) |
| --- | --- |
| Archivo de entrada | Video MP4 H.264 + AAC 48 kHz estéreo — **354.6 MB** (**1 h 13 min 03 s** / `4,382.8 s`) |
| Tiempo total (extracción + modelo + transcripción + párrafos) | **66.67 s** (**65.7× tiempo real**) |
| Salida generada (`.txt`) | **68.4 KB** — **11,494 palabras** · **67,292 caracteres** · **228 párrafos automáticos** |
| Memoria máxima (`maximum resident set size`) | **479 MiB RSS** · **0 swaps** (ventana deslizante de RAM constante) |

### 3. Huella del sistema

- **Tamaño de `MyVoice.app` (Release, stripped):** `2.5 MB` (binario nativo)
- **Modelo cuantizado INT4 (`en-es-it-pt.tzf`):** `35 MB` (~42 MB con Silero VAD, `tinylid` y `tinypar`)
- **Carga en frío del modelo:** `191 ms` · **Detección de idioma (`tinylid`):** `22 ms` carga / `72–134 ms` inferencia (5/5 aciertos)
- **RAM en reposo:** **`0 MB`** de modelos cargados (descarga automática tras 5 min de inactividad)

</details>

---

## Comparativa

| Característica | **My-Voice** | Wispr Flow / Aqua Voice | Superwhisper / MacWhisper | Apple Dictation / `SFSpeech` |
| --- | --- | --- | --- | --- |
| **Privacidad** | **100% local y offline** | Nube (envía tu audio) | Local (Whisper) | Local / híbrido |
| **Precio y licencia** | **Gratis · Apache-2.0** | Suscripción mensual | Freemium / licencia Pro | Incluido en macOS |
| **Peso del modelo** | **35 MB (INT4)** | Nube | 500 MB – 3 GB | Integrado en sistema |
| **Tamaño de la app** | **2.0 MB nativa Swift 6** | ~150+ MB | ~100–300 MB | Integrado |
| **Transcripción en vivo** | **Streaming en tiempo real** | Sí (con latencia de red) | Batch al soltar (en la mayoría) | Sí (se corta en audios largos) |
| **Audios largos (`1 h+`, `.opus`)** | **Sí · 65.7× RT · RAM constante** | No aplica / límites | Sí (más pesado en RAM/GPU) | Falla en `.opus` y corta > 1 min |
| **Context Biasing (pantalla + diccionario)** | **Sí (ventana AX + 500 chars)** | Sí (nube) | Limitado / prompts | No |
| **Anti-Bluetooth HFP (AirPods)** | **Sí (prefiere mic interno)** | No | Variable | No |

---

## Diseñado para dictar sin fricción

### 5 activadores globales sin chocar con tus atajos

Elige el que mejor se adapte a tu flujo desde la barra de menú o **Preferencias**:

| Activador | Modo | Por qué existe |
| --- | --- | --- |
| **`⌘ Izq + ⌘ Der`** *(por defecto)* | Toggle (inicia / detiene) | Dos pulgares sobre ambas teclas Command vía IOKit: cero conflictos con cualquier app de macOS |
| **`⌥ Izq + ⌥ Der`** | Toggle | Alternativa simétrica para teclados donde prefieres no tocar `⌘` |
| **`⌥ Derecho ×2`** | Toggle | Doble toque rápido en una sola mano |
| **Mantener `⌥ Derecho`** | Push-to-Talk | Habla mientras sostienes la tecla; suelta y el texto aparece al instante |
| **`⌃⌥Espacio`** | Toggle (Carbon) | Atajo clásico global que funciona incluso sin permisos de Accesibilidad |

### Detalles de ingeniería que se notan al usarlo todos los días

- **HUD cápsula con 3 estilos y modo compacto:** elige entre **Traslúcido (Apple Glass)**, **Oscuro (Titanio)** o **Claro (Porcelana)** desde la barra de menú o Preferencias, con **6 barras duales animadas a 60 fps**, modo **mini-píldora compacta**, y posición personalizable (**Abajo centrado**, **Arriba bajo el notch**, **Seguir al cursor** en vivo con pausa al pasar encima, o **arrastrar y recordar**).
- **Alerta de micrófono mudo + micro-sonidos propios + háptica:** si pasan `> 3.2 s` sin señal audible, el HUD cambia a borde ámbar con aviso *"No se detecta voz · revisa el micrófono"* (expandiéndose incluso en modo compacto). Incluye micro-tonos armónicos sintetizados en memoria (cero archivos extra) y pulso háptico sutil en trackpad.
- **Espaciado inteligente al cursor:** inspecciona el carácter inmediatamente anterior al cursor mediante Accessibility (`AXSelectedTextRange`) para evitar palabras pegadas (`TRANSCRIBE` + `Esto` → `TRANSCRIBE Esto`) y restaura tu portapapeles original tras pegar (con tope de seguridad de 4 MB).
- **Context Biasing automático (sin reentrenar):** combina tu diccionario personal (*MandaLemon, My-Sound, Bun, Swift, FFmpeg…*) con el título de la ventana activa y hasta 500 caracteres previos al cursor — omitiendo automáticamente `AXSecureTextField` (campos de contraseña).
- **Protección contra modo Bluetooth HFP:** en modo automático, `MicrophoneCatalog` (CoreAudio) prefiere el micrófono integrado del Mac cuando usas AirPods o audífonos Bluetooth, evitando que tu música o llamada caiga a calidad telefónica de 8 kHz. También puedes elegir cualquier micrófono manualmente desde la barra de menú.
- **Sesiones largas sin fugas ni recortes:** filtro pasa-altos de 80 Hz sin bajar el volumen del sistema (*no audio ducking*), reinicio limpio de `AVAudioEngine` tras *sleep/wake* o cambios de auriculares, fusión de chunks (*coalescing*) sin trabas en el hilo principal, rotación transparente de sesión en pausas naturales (135 s–185 s), historial de los últimos 10 dictados e inicio automático con macOS (`SMAppService.mainApp`).

---

## Windows y ecosistema Dockito (`MyVoiceWindows/`)

Además de macOS, el repositorio incluye el crate en **Rust puro (`edition = "2024"`)** [`myvoice-win`](MyVoiceWindows/), diseñado específicamente para integrarse con cero fricción en [**Dockito**](https://github.com/jcv47/dockito) (`windows = "0.62"`, dibujo por software BGRA + vidrio WinRT `Composition`) o en una app standalone de Windows:

- **Peso mínimo:** suma solo **~0.6 MB** al `.exe` con `lto = true` y `strip = true` (los modelos de 35 MB se descargan bajo demanda en `%LOCALAPPDATA%\TinyASR\models`, manteniendo **0 MB de RAM en reposo**).
- **Backend Win32 completo (`#[cfg(windows)]`):** captura WASAPI (evitando Bluetooth HFP), hook global `WH_KEYBOARD_LL` (`Ctrl+Ctrl`, `Alt+Alt`, `Alt Der ×2`, Push-to-Talk), contexto de ventana vía UI Automation (sin contraseñas), `SendInput Ctrl+V` con defensa UIPI y micro-sonidos WAV en memoria vía `PlaySoundW`.
- **Renderizador BGRA listo para Dockito:** `hud_draw.rs` pinta las 6 barras duales directamente sobre el buffer BGRA (`&mut [u32]`) de Dockito sin crates de UI extra.
- **Guía de integración paso a paso:** ver [`MyVoiceWindows/DOCKITO_INTEGRATION.md`](MyVoiceWindows/DOCKITO_INTEGRATION.md).

---

## Usar `TinyASRSwift` en tus propias apps

`TinyASRSwift` se distribuye como paquete **Swift 6** con `CTinyASR.xcframework` y **cero `unsafeFlags`**, listo para agregarse como dependencia local o remota en cualquier app macOS (ya impulsa la transcripción offline por CLI, MCP y UI de [MandaLemon](https://github.com/luisrodriguez-rgb/MandaLemon)).

### 1. Transcribir un archivo (`.m4a`, `.mp3`, `.opus`, `.mp4`) a texto o `.srt` con autodetección de idioma

```swift
import Foundation
import TinyASRSwift

let pack = try TinyASRModelStore.shared.resolvePack(named: "en-es-it-pt")
let model = try TinyASRModel(pack: pack)

let detector = pack.languageIDURL.flatMap {
    try? TinyASRLanguageDetector(modelURL: $0, vadURL: pack.vadURL)
}

let result = try TinyASRFileTranscriber.transcribeFile(
    at: URL(fileURLWithPath: "/ruta/clase.mp4"),
    model: model,
    language: nil, // nil = detecta idioma automáticamente con tinylid
    detector: detector,
    fallbackLanguage: "es",
    ffmpegURL: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
)

print(result.text)
let subtitlesSRT = result.formatted(as: .srt)
```

### 2. Streaming en vivo con Context Biasing

```swift
import TinyASRSwift

let pack = try TinyASRModelStore.shared.resolvePack(named: "en-es-it-pt")
let model = try TinyASRModel(pack: pack)

let context = TinyASRContext(phrases: ["My-Voice", "TinyASRSwift", "MandaLemon", "Swift 6"])
let session = try TinyASRSession(
    model: model,
    language: "es",
    options: .init(beam: 4, context: context)
)

// Envía bloques PCM Float32 mono a 16 kHz desde tu tap de micrófono
for event in session.push(pcm16kChunk) {
    switch event {
    case .partial(let words):
        print("En vivo:", TinyASRFormatter.joinWords(words))
    case .final(let words):
        print("Confirmado:", TinyASRFormatter.joinWords(words))
    case .partialCleared:
        break
    }
}

let trailingEvents = session.finish()
```

---

## Arquitectura

<div align="center">
  <img src="docs/assets/architecture.svg" alt="Arquitectura del monorepo My-Voice: libtinyasr.a, CTinyASRBridge, TinyASRSwift, MyVoice.app e integraciones" width="980" />
</div>

```text
My-Voice/
├── TinyASRSwift/               # Paquete Swift 6 reutilizable para Apple Silicon (cero unsafeFlags)
│   ├── Sources/CTinyASRBridge/ # Puente C11 hacia Apple GCD P-cores y reloj monotónico
│   ├── Sources/TinyASRSwift/   # ModelStore, Model, Session, FileTranscriber, LanguageDetector, Formatter
│   ├── Tests/                  # 5 pruebas Swift Testing
│   └── scripts/                # build_xcframework.sh, install_shared_models.sh, run_tests.sh
├── MyVoice/                    # App nativa macOS de barra de menú (~2.5 MB)
│   ├── Sources/MyVoiceCore/    # AudioCaptureEngine, MicrophoneCatalog, CaretContext, DictationCoordinator, Settings
│   ├── Sources/MyVoiceApp/     # AppDelegate, GlobalHotKeyManager, DictationHUDPanel, FeedbackEngine, PreferencesView
│   ├── Resources/AppIcon.icns  # Ícono nativo macOS (titanio anodizado + LED bermellón)
│   ├── Tests/                  # 7 pruebas Swift Testing
│   └── scripts/                # bundle_app.sh, run_tests.sh
├── MyVoiceWindows/             # Crate Rust puro (`myvoice-win`, edition 2024) listo para Windows / Dockito
│   ├── src/                    # config, dsp, text, models, hud_draw (BGRA), engine + backend Win32 (`src/win/*`)
│   └── DOCKITO_INTEGRATION.md  # Guía paso a paso + adaptador `src/dock/voice.rs` para jcv47/dockito
└── docs/assets/                # Logo, banner hero, gráfico de benchmarks y diagrama de arquitectura
```

---

## Pruebas automatizadas

El repositorio incluye **18 pruebas automatizadas** (12 en Swift 6 con `-warnings-as-errors` + 6 en Rust):

```bash
# 5 pruebas en TinyASRSwift (modelos, sesiones, formateo SRT/timestamps, decodificación, detección)
./TinyASRSwift/scripts/run_tests.sh

# 7 pruebas en MyVoice (espaciado al cursor, Context Biasing, historial, alertas de silencio y dictado)
./MyVoice/scripts/run_tests.sh

# 6 pruebas en MyVoiceWindows (config KV, DSP/resampler 16 kHz, WAV, espaciado, render BGRA y motor ASR)
cargo test --manifest-path MyVoiceWindows/Cargo.toml
```

Si quieres ejecutar además las pruebas de integración contra tus propios audios reales (`.m4a`, `.opus`, `.mp4`), pasa las rutas mediante variables de entorno:

```bash
TINYASR_TEST_M4A="/ruta/nota.m4a" \
TINYASR_TEST_OPUS="/ruta/voz.opus" \
./TinyASRSwift/scripts/run_tests.sh
```

---

## Firma local para conservar permisos entre recompilaciones

macOS invalida el permiso de **Accesibilidad** cuando cambia la firma ad-hoc (`-`) de una app recompilada. Para no volver a autorizarla cada vez que compiles:

1. Abre **Acceso a Llaveros** → menú **Acceso a Llaveros → Asistente para Certificados → Crear un certificado…**
2. Nombre: **`My-Voice Local Dev`**, Tipo de identidad: *Raíz autofirmada*, Tipo de certificado: *Firma de código*.
3. Haz doble clic sobre el certificado en *Inicio de sesión → Mis certificados* → **Confiar** → *Confiar siempre*.
4. Ejecuta `./MyVoice/scripts/bundle_app.sh --install`: el script detecta automáticamente el certificado del Llavero y firma la app con identidad estable.

---

## Licencia y créditos

Distribuido bajo licencia **Apache License 2.0** (ver [LICENSE](LICENSE) y [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
Construido sobre el motor de reconocimiento de voz [dkaraush/tinyasr](https://github.com/dkaraush/tinyasr) (Apache-2.0) y Silero VAD (MIT).
