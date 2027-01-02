<div align="center">

<img src="docs/assets/logo.png" alt="My-Voice Logo" width="118" height="118" />

# My-Voice

**Dictado global en tiempo real y transcripción 100% local para macOS** · backend para Windows en fase experimental.
Un solo motor **Rust INT4** ([TinyASR](https://github.com/dkaraush/tinyasr), 0 dependencias) impulsando una app nativa **Swift 6** en macOS (**2.8 MB**) y el crate experimental **`myvoice-win`** en Rust puro para Windows / [Dockito](https://github.com/jcv47/dockito) (**+~0.6 MB** estimados).
Sin nube. Sin suscripciones. Sin telemetría.

[![Descargar para Mac](https://img.shields.io/badge/Descargar_para_Mac-E84A27?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/luisrodriguez-rgb/My-Voice/releases/latest)

Gratis · 41 MB · Mac con chip M1 o posterior y macOS 13+

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B_Apple_Silicon-16171A?style=flat-square&logo=apple&logoColor=F4F2ED)](MyVoice/)
[![Windows 10/11](https://img.shields.io/badge/Windows_10%2F11-experimental_(Rust)-16171A?style=flat-square&logo=rust&logoColor=C8B89D)](MyVoiceWindows/DOCKITO_INTEGRATION.md)
[![Swift 6](https://img.shields.io/badge/Swift-6_Strict_Concurrency-16171A?style=flat-square&logo=swift&logoColor=E84A27)](TinyASRSwift/)
[![Binario](https://img.shields.io/badge/Peso-2.8_MB_Mac_%7C_%2B0.6_MB_Win-E84A27?style=flat-square)](docs/assets/architecture.svg)
[![Modelo 35 MB](https://img.shields.io/badge/Modelo_INT4-35_MB-16171A?style=flat-square)](TinyASRSwift/)
[![Apache-2.0](https://img.shields.io/badge/Licencia-Apache_2.0-16171A?style=flat-square)](LICENSE)

[Así se ve](#así-se-ve) · [Instalación rápida](#instalación-rápida) · [macOS vs. Windows](#macos-vs-windows) · [Benchmarks reales](#benchmarks-reales-apple-m5) · [Comparativa](#comparativa-frente-a-alternativas) · [Atajos y UX](#diseñado-para-dictar-sin-fricción) · [SDKs (Swift 6 y Rust)](#usar-el-motor-en-tus-propias-apps) · [Pruebas](#pruebas-automatizadas)

<br />

<img src="docs/assets/hero-banner.jpg" alt="My-Voice HUD flotante escuchando con 6 barras duales animadas y dictado local en tiempo real" width="920" />

</div>

---

## Así se ve

<div align="center">
  <img src="docs/assets/capturas-barra.png" alt="La barra de My-Voice: escribiendo mientras hablas, en modo compacto, con el tema claro y avisando de que el micrófono no capta nada" width="980" />
  <br /><br />
  <img src="docs/assets/captura-archivos.png" alt="Ventana para transcribir audio o video con el texto de una nota de voz y los botones para guardarlo o copiarlo" width="980" />
</div>

---

## Instalación rápida

### Descargar la app para Mac

1. Descarga el `.dmg` de la [última versión](https://github.com/luisrodriguez-rgb/My-Voice/releases/latest), ábrelo y arrastra **MyVoice** a **Applications**.
2. Ábrela. La primera vez macOS la bloquea, porque no está verificada por Apple: ve a **Ajustes del Sistema → Privacidad y seguridad** y pulsa **Abrir igualmente**.
3. Da permiso a **Micrófono** y **Accesibilidad**. Pulsa **`⌘ + ⌘`**, habla y vuelve a pulsar **`⌘ + ⌘`**.

Los modelos de voz vienen dentro, así que funciona sin internet desde el principio.

### Compilar en macOS (Apple Silicon, macOS 13+)

Requiere **Swift 6** (Xcode o Command Line Tools) y **Rust (`cargo`)** solo para la primera compilación de `libtinyasr.a`.

```bash
git clone https://github.com/luisrodriguez-rgb/My-Voice.git && cd My-Voice

# 1. Compilar el XCFramework nativo (SIMD ARM64 + Apple GCD P-cores)
./TinyASRSwift/scripts/build_xcframework.sh

# 2. Instalar los modelos compartidos (~42 MB en ~/Library/Application Support/TinyASR/models)
./TinyASRSwift/scripts/install_shared_models.sh

# 3. Compilar, firmar e instalar /Applications/MyVoice.app
./MyVoice/scripts/bundle_app.sh --install && open /Applications/MyVoice.app
```

> **Primer uso en macOS:** abre el ícono de micrófono en la barra de menú → **Preferencias y Diccionario… → Permisos** y habilita **Micrófono** y **Accesibilidad** (para pegar directo donde esté tu cursor). Pulsa **`⌘ + ⌘`** en cualquier app, habla y vuelve a pulsar **`⌘ + ⌘`**.

#### Crear un instalador

```bash
./MyVoice/scripts/package_dmg.sh
```

Genera `MyVoice/build/My-Voice-<versión>-arm64.dmg` (~41 MB) con los modelos dentro: quien lo instala no compila nada ni necesita internet. Sin un certificado *Developer ID* y la notarización de Apple, macOS bloquea la primera apertura en otros Mac y hay que autorizarla en **Ajustes del Sistema → Privacidad y seguridad**.

### Windows 10/11 (crate Rust `myvoice-win` · experimental)

> **Estado:** es una librería, no una app: no incluye ejecutable, ventana ni instalador. Compila y pasa sus pruebas en Windows Server 2025 (GitHub Actions), pero el micrófono, los atajos y el pegado todavía no se han probado a mano en un equipo real. La descarga de modelos la implementa quien integra el crate.

Requiere **Rust (`edition = "2024"`)**. Usa exactamente **`windows = "0.62"`** (misma versión que [`jcv47/dockito`](https://github.com/jcv47/dockito)), sin `serde`, sin WebView y sin Electron.

```bash
git clone https://github.com/luisrodriguez-rgb/My-Voice.git && cd My-Voice

# 1. Descargar solo el código fuente Rust de tinyasr (~1.4 MB, evita bajar >1 GB de modelos binarios)
./MyVoiceWindows/scripts/fetch_tinyasr_src.sh

# 2. Verificar el backend Win32 y ejecutar las pruebas del crate
cargo test --locked --manifest-path MyVoiceWindows/Cargo.toml
```

> **Integración directa en Dockito:** sigue los 4 pasos y el adaptador listo `src/dock/voice.rs` en [`MyVoiceWindows/DOCKITO_INTEGRATION.md`](MyVoiceWindows/DOCKITO_INTEGRATION.md). Los modelos de 35 MB viven en `%LOCALAPPDATA%\TinyASR\models`, fuera del `.exe`.

---

## macOS vs. Windows

Las cifras de Windows son **estimaciones**, no mediciones. Ambas versiones comparten el mismo motor **Rust INT4 (`tinyasr`)**, el mismo dibujo de 6 barras duales bermellón/plata, el mismo espaciado inteligente al cursor, *Context Biasing* y alerta de micrófono mudo (`> 3.2 s`):

| Dimensión | **macOS (`MyVoice.app` + `TinyASRSwift`)** | **Windows (`myvoice-win` + `Dockito`)** |
| --- | --- | --- |
| **Stack** | Swift 6 + SwiftUI/AppKit + Rust (`CTinyASR.xcframework`) | **100% Rust (`edition 2024`)** + Win32 / WinRT (`windows 0.62`) |
| **Peso del binario** | **2.8 MB** (`.app` completa ~4.5 MB con ícono Retina) | `+~0.6 MB` estimados dentro de `dockito.exe` |
| **Modelos en disco** | ~35 MB en `~/Library/Application Support/TinyASR/models` | ~35 MB en `%LOCALAPPDATA%\TinyASR\models` (descarga a cargo del integrador) |
| **RAM en reposo** | ~60–80 MB de *footprint* tras dictar: el modelo se libera a los 5 min, pero el sistema retiene parte de esa memoria | Sin medir (mismo auto-unload a los 5 min) |
| **CPU / SIMD** | Apple Silicon **NEON** + Apple GCD P-cores (`63–113× RT`) | **x86_64 AVX2 / ARM64 NEON** · pool 4 hilos (sin medir) |
| **HUD y vidrio** | `NSVisualEffectView(.hudWindow)` + SwiftUI 60 fps | Solo dibujo de barras (`hud_draw.rs` BGRA); la ventana y el vidrio los pone la app anfitriona |
| **Captura de audio** | `AVAudioEngine` + HPF 80 Hz + Anti-Bluetooth HFP | WASAPI `IAudioCaptureClient` + HPF 80 Hz + Anti-HFP |
| **Atajos globales** | `⌘+⌘`, `⌥+⌥`, `⌥ Der ×2`, Hold `⌥ Der`, `⌃⌥Espacio` | `Ctrl+Ctrl`, `Alt+Alt`, `Alt Der ×2`, Hold `Alt Der`, `Ctrl+Alt+Espacio` |
| **Contexto y pegado** | `AXUIElement` (sin contraseñas) + `CGEvent (⌘V)` | `UI Automation` (sin contraseñas) + `SendInput (Ctrl+V)` + defensa UIPI |
| **Audio / Háptica** | Micro-sonidos WAV en memoria + trackpad háptico | Micro-sonidos WAV en memoria (`PlaySoundW`, 0 archivos en disco) |

---

## Benchmarks reales (Apple M5)

Medidos localmente sobre **audios reales de WhatsApp** y un **video MP4 de una clase universitaria completa de 73 minutos (354.6 MB)**, comparando `TinyASRSwift` (4 P-cores vía Apple GCD) contra `Apple SFSpeechRecognizer` en el dispositivo.

<div align="center">
  <img src="docs/assets/benchmark-chart.svg" alt="Cinco audios de WhatsApp: My-Voice tarda 5.3 s en total y Apple SFSpeechRecognizer 21.1 s. Un video MP4 de 73 minutos se transcribe en 1 min 7 s." width="980" />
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
| Memoria máxima (`maximum resident set size`) | **479 MiB RSS** · **0 swaps** (crece con la duración: el audio decodificado se carga completo, ~230 MB por hora) |

### 3. Huella del sistema

- **Tamaño del binario:** `2.8 MB` en macOS (`MyVoice.app`) · `+~0.6 MB` al integrarse en Windows (`Dockito`)
- **Modelo cuantizado INT4 (`en-es-it-pt.tzf`):** `35 MB` (~42 MB con Silero VAD, `tinylid` y `tinypar`)
- **Carga en frío del modelo:** `191 ms` · **Detección de idioma (`tinylid`):** `22 ms` carga / `72–134 ms` inferencia (5/5 aciertos)
- **RAM en reposo:** el modelo se descarga tras 5 min de inactividad; el proceso conserva ~60–80 MB de *footprint* que el asignador de memoria no devuelve al sistema

</details>

---

## Comparativa frente a alternativas

| Característica | **My-Voice** | Wispr Flow / Aqua Voice | Superwhisper / MacWhisper | Dictado nativo (macOS / Win) |
| --- | --- | --- | --- | --- |
| **Plataformas** | **macOS** (Windows experimental) | macOS / Windows | Solo macOS | Dependiente del SO |
| **Privacidad** | **100% local y offline** | Nube (envía tu audio) | Local (Whisper) | Híbrido / nube |
| **Precio y licencia** | **Gratis · Apache-2.0** | Suscripción mensual | Freemium / licencia Pro | Incluido en SO |
| **Peso del modelo** | **35 MB (INT4)** | Nube | 500 MB – 3 GB | Integrado |
| **Tamaño del binario** | **2.8 MB Mac / +0.6 MB Win** | ~150+ MB | ~100–300 MB | Integrado |
| **Transcripción en vivo** | **Streaming en tiempo real** | Sí (con latencia de red) | Batch al soltar (en la mayoría) | Sí (se corta en audios largos) |
| **Audios largos (`1 h+`, `.opus`)** | **Sí · 65.7× RT** | No aplica / límites | Sí (más pesado en RAM/GPU) | Falla en `.opus` y corta > 1 min |
| **Context Biasing (pantalla + diccionario)** | **Sí (AX / UIA + 500 chars)** | Sí (nube) | Limitado / prompts | No |
| **Anti-Bluetooth HFP (AirPods)** | **Sí** | No | Variable | No |

---

## Diseñado para dictar sin fricción

### 5 activadores globales sin chocar con tus atajos

| Modo | En macOS | En Windows (`myvoice-win`) | Comportamiento |
| --- | --- | --- | --- |
| **Doble tecla simétrica *(defecto)*** | **`⌘ Izq + ⌘ Der`** | **`Ctrl Izq + Ctrl Der`** | Toggle (inicia / detiene) sin chocar con atajos ni menú Inicio |
| **Alternativa simétrica** | **`⌥ Izq + ⌥ Der`** | **`Alt Izq + Alt Der`** | Toggle con dos pulgares |
| **Una sola mano** | **`⌥ Derecho ×2`** | **`Alt Derecho ×2`** | Doble toque rápido |
| **Push-to-Talk** | **Mantener `⌥ Der`** | **Mantener `Alt Der`** | Habla mientras sostienes; suelta e inserta |
| **Atajo clásico** | **`⌃⌥Espacio`** | **`Ctrl+Alt+Espacio`** | Compatible en cualquier teclado |

### Detalles de ingeniería que se notan todos los días

- **HUD cápsula con 3 estilos y modo compacto:** elige entre **Traslúcido (Apple Glass)**, **Oscuro (Titanio)** o **Claro (Porcelana)** con **6 barras duales animadas a 60 fps**, modo **mini-píldora compacta** (`208 × 54 pt`) y posición personalizable (**Abajo centrado**, **Arriba bajo el notch**, **Seguir al cursor** con pausa al pasar encima, o **arrastrar y recordar**).
- **Alerta de micrófono mudo + micro-sonidos propios + háptica:** si pasan `> 3.2 s` sin señal audible, o el micrófono se desconecta a mitad del dictado, el HUD cambia a borde ámbar con aviso *"No se detecta voz · revisa el micrófono"* (expandiéndose incluso en modo compacto). Incluye micro-tonos armónicos sintetizados en memoria (cero archivos `.wav` en disco) y pulso háptico sutil en trackpad (macOS).
- **Espaciado inteligente al cursor:** inspecciona el carácter previo al cursor (`AXSelectedTextRange` en macOS / `UI Automation` en Windows) para evitar palabras pegadas (`TRANSCRIBE` + `Esto` → `TRANSCRIBE Esto`) y restaura tu portapapeles original tras pegar (hasta 64 MB en macOS; te avisa si no pudo).
- **El dictado no sale de tu Mac por el portapapeles:** el texto se escribe solo para este equipo (sin Portapapeles Universal / Handoff) y, mientras se pega, lleva las marcas que respetan los gestores de portapapeles para no guardarlo.
- **Transcribe archivos:** **Transcribir audio o video…** en la barra de menú abre grabaciones, videos y notas de voz de WhatsApp (`.opus`), detecta el idioma y guarda el resultado como texto, texto con tiempos o subtítulos `.srt`. WebM y MKV necesitan `ffmpeg`.
- **En Windows,** el dictado se marca para que no entre en el historial del portapapeles (`Win+V`) ni se sincronice con la nube.
- **Sin palabras cortadas:** el micrófono abre antes de cargar el modelo (el sonido de inicio confirma que ya escucha) y, al detener, espera el último bloque de audio antes de transcribir.
- **Context Biasing automático (sin reentrenar):** combina tu diccionario personal (*Dockito, MandaLemon, My-Voice, Rust, Swift…*) con el título de la ventana activa y hasta 500 caracteres previos al cursor — omitiendo siempre campos de contraseña (`AXSecureTextField` / `CurrentIsPassword`).
- **Protección contra modo Bluetooth HFP y sesiones largas:** prefiere el micrófono integrado/cableado sobre auriculares Bluetooth Hands-Free, aplica filtro pasa-altos de 80 Hz sin *audio ducking*, fusiona chunks (*coalescing*) sin trabas en el hilo UI, rota sesiones en pausas naturales (135 s–185 s) y libera la RAM tras 5 min de inactividad.

---

## Usar el motor en tus propias apps

### 1. En macOS con Swift 6 (`TinyASRSwift`)

`TinyASRSwift` se integra con **cero `unsafeFlags`** en cualquier proyecto Swift (ya impulsa la transcripción offline por CLI, MCP y UI de [MandaLemon](https://github.com/luisrodriguez-rgb/MandaLemon)):

```swift
import Foundation
import TinyASRSwift

let pack = try TinyASRModelStore.shared.resolvePack(named: "en-es-it-pt")
let model = try TinyASRModel(pack: pack)

let detector = try? TinyASRLanguageDetector(pack: pack)

let result = try TinyASRFileTranscriber.transcribeFile(
    at: URL(fileURLWithPath: "/ruta/clase.mp4"),
    model: model,
    language: nil, // nil = detecta idioma automáticamente con tinylid
    detector: detector,
    fallbackLanguage: "es",
    ffmpegURL: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
)

print(result.formatted(as: .plainText))
let subtitlesSRT = result.formatted(as: .srt)
```

### 2. En Windows con Rust (`myvoice-win`)

Pensado para conectarse con cero fricción a un bucle Win32 existente como el de [Dockito](https://github.com/jcv47/dockito) (ver adaptador completo en [`MyVoiceWindows/DOCKITO_INTEGRATION.md`](MyVoiceWindows/DOCKITO_INTEGRATION.md)):

```rust
use myvoice_win::{ModelStore, VoiceConfig, VoiceEngine, apply_leading_space};
use std::sync::Arc;

let engine = VoiceEngine::start(
    ModelStore::shared(),
    Arc::new(|snap| {
        // Despertar tu bucle Win32 (PostMessageW) y pintar snap.audio_level con hud_draw.rs
        let _ = (snap.phase, snap.live_text, snap.is_microphone_silent);
    }),
    Arc::new(|res| {
        let ready = apply_leading_space(&res.text, Some('.'));
        println!("Texto listo para insertar: {ready}");
    }),
    None,
);

engine.begin_session(VoiceConfig::default(), None);
```

---

## Arquitectura

<div align="center">
  <img src="docs/assets/architecture.svg" alt="Arquitectura multiplataforma de My-Voice: motor Rust tinyasr compartido entre macOS (Swift 6) y Windows (Rust / Dockito)" width="980" />
</div>

```text
My-Voice/
├── TinyASRSwift/               # Paquete Swift 6 para macOS Apple Silicon (cero unsafeFlags)
│   ├── Sources/CTinyASRBridge/ # Puente C11 hacia Apple GCD P-cores y reloj monotónico
│   ├── Sources/TinyASRSwift/   # ModelStore, Model, Session, FileTranscriber, LanguageDetector, Formatter
│   ├── Tests/                  # 6 pruebas Swift Testing
│   └── scripts/                # build_xcframework.sh, install_shared_models.sh, run_tests.sh
├── MyVoice/                    # App nativa macOS de barra de menú (~2.8 MB)
│   ├── Sources/MyVoiceCore/    # AudioCaptureEngine, MicrophoneCatalog, CaretContext, DictationCoordinator, Settings
│   ├── Sources/MyVoiceApp/     # AppDelegate, GlobalHotKeyManager, DictationHUDPanel, FeedbackEngine, PreferencesView
│   ├── Resources/AppIcon.icns  # Ícono nativo macOS (titanio anodizado + LED bermellón)
│   ├── Resources/MyVoice.entitlements # Permiso de micrófono para el hardened runtime
│   ├── Tests/                  # 26 pruebas Swift Testing
│   └── scripts/                # bundle_app.sh, package_dmg.sh, run_tests.sh
├── MyVoiceWindows/             # Crate Rust puro (`myvoice-win`, edition 2024 + windows 0.62) para Windows / Dockito
│   ├── src/                    # config (KV), dsp, text, models, hud_draw (BGRA), engine + backend Win32 (`src/win/*`)
│   ├── scripts/                # fetch_tinyasr_src.sh (sparse checkout ~1.4 MB de tinyasr)
│   └── DOCKITO_INTEGRATION.md  # Guía paso a paso + adaptador `src/dock/voice.rs` para jcv47/dockito
├── scripts/                    # fetch_tinyasr.sh: versión fija del motor + SHA-256 de los modelos
├── .github/workflows/ci.yml    # Pruebas en macOS y Windows en cada pull request
└── docs/assets/                # Logo, banner hero, capturas, gráfico de benchmarks y diagrama de arquitectura
```

---

## Pruebas automatizadas

El repositorio incluye **46 pruebas automatizadas** (32 en Swift 6 con `-warnings-as-errors` + 14 en Rust). GitHub Actions las ejecuta en macOS y Windows en cada pull request.

Una de ellas dicta frases en español e inglés con las voces de macOS, sin abrir el micrófono, y falla si se pierde la primera o la última palabra o si se equivoca en más del 15 %. Las que usan el modelo requieren tenerlo instalado, y 2 solo comprueban algo si les pasas tus propios audios:

```bash
# 6 pruebas en TinyASRSwift (modelos, sesiones, formateo SRT/timestamps, decodificación, detección)
./TinyASRSwift/scripts/run_tests.sh

# 26 pruebas en MyVoice macOS (reconocimiento con voz, transcripción de archivos, audio sin cortes, portapapeles, micrófono mudo o desconectado, espaciado, historial y dictado)
./MyVoice/scripts/run_tests.sh

# 14 pruebas en MyVoiceWindows + chequeo estático del backend Win32 (windows 0.62)
cargo test --locked --manifest-path MyVoiceWindows/Cargo.toml
cargo check --locked --manifest-path MyVoiceWindows/Cargo.toml --target x86_64-pc-windows-msvc
```

### Versiones fijadas

[`scripts/fetch_tinyasr.sh`](scripts/fetch_tinyasr.sh) descarga un commit concreto de `tinyasr` y comprueba el SHA-256 de cada modelo antes de usarlo, así que un cambio en ese repositorio no llega a My-Voice hasta que se actualiza aquí.

### Con tus propios audios

Si quieres ejecutar además las pruebas de integración contra tus propios audios reales (`.m4a`, `.opus`, `.mp4`), pasa las rutas mediante variables de entorno:

```bash
TINYASR_TEST_M4A="/ruta/nota.m4a" \
TINYASR_TEST_OPUS="/ruta/voz.opus" \
./TinyASRSwift/scripts/run_tests.sh
```

---

## Firma local en macOS para conservar permisos entre recompilaciones

macOS invalida el permiso de **Accesibilidad** cuando cambia la firma ad-hoc (`-`) de una app recompilada. Para no volver a autorizarla cada vez que compiles:

1. Abre **Acceso a Llaveros** → menú **Acceso a Llaveros → Asistente para Certificados → Crear un certificado…**
2. Nombre: **`My-Voice Local Dev`**, Tipo de identidad: *Raíz autofirmada*, Tipo de certificado: *Firma de código*.
3. Haz doble clic sobre el certificado en *Inicio de sesión → Mis certificados* → **Confiar** → *Confiar siempre*.
4. Ejecuta `./MyVoice/scripts/bundle_app.sh --install`: el script detecta automáticamente el certificado del Llavero y firma la app con identidad estable.

El script firma siempre con **hardened runtime**, que impide que otros programas inyecten código en My-Voice para aprovechar sus permisos de Micrófono y Accesibilidad.

---

## Licencia y créditos

Distribuido bajo licencia **Apache License 2.0** (ver [LICENSE](LICENSE) y [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
Construido sobre el motor de reconocimiento de voz [dkaraush/tinyasr](https://github.com/dkaraush/tinyasr) (Apache-2.0) y Silero VAD (MIT).
