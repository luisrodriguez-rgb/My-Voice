# My-Voice

Dictado global 100% offline para macOS (Apple Silicon, macOS 13+) y paquete reutilizable **Swift 6** sobre [TinyASR](https://github.com/dkaraush/tinyasr) (Apache-2.0).

Todo el audio se procesa localmente en tu Mac con kernels SIMD en Rust + paralelismo nativo de Apple GCD — sin nube, sin suscripciones y sin telemetría.

## Contenido del monorepo

```text
My-Voice/
├── TinyASRSwift/   # Paquete Swift 6 reutilizable (XCFramework + puente GCD + sesiones streaming, archivos, SRT y tinylid)
└── MyVoice/        # App nativa de barra de menú para dictado global en cualquier app de macOS (~2 MB)
```

## Características principales

### `MyVoice` (App de dictado global)
- **Activación global sin conflictos:** por defecto **`⌘ Izquierdo + ⌘ Derecho` a la vez (`⌘ + ⌘`)**, además de **`⌥ + ⌥`**, doble toque en **`⌥ Derecho`**, **Push-to-Talk** manteniendo **`⌥ Derecho`** y **`⌃⌥Espacio`**.
- **Inserción directa con espaciado inteligente:** lee el carácter previo al cursor para añadir espacio automático cuando hace falta (`TRANSCRIBE` + `Esto` → `TRANSCRIBE Esto`), espera a que sueltes los modificadores, pega con `⌘V` aislado (`.privateState` → `.cghidEventTap`) y restaura tu portapapeles original (con tope de seguridad de 4 MB).
- **Diccionario personal + Contexto automático (Context Biasing):** combina tu diccionario editable (*MandaLemon, My-Sound, Bun, Swift, FFmpeg...*) con el título de la ventana activa y hasta 500 caracteres previos al cursor (saltando campos de contraseña) para reconocer nombres propios y símbolos en pantalla sin reentrenar.
- **Control de micrófono CoreAudio (anti-Bluetooth HFP):** menú dinámico de micrófonos que en modo automático prefiere el micrófono integrado del Mac sobre auriculares Bluetooth (evitando que los AirPods bajen a modo HFP de baja calidad).
- **HUD flotante no intrusivo (`nonactivatingPanel`):** muestra ondas de voz y transcripción en vivo sin robar el foco del campo de texto activo.
- **Resiliencia en sesiones largas y audio real:** filtro pasa-altos de 80 Hz (sin *ducking* del volumen del sistema), rotación inteligente en pausas (135 s–185 s), historial reciente de los últimos 10 dictados, descarga automática de RAM tras inactividad e inicio automático con macOS (`SMAppService.mainApp`).

### `TinyASRSwift` (Librería Swift 6 compartida)
- Empaquetado como `CTinyASR.xcframework` (**cero `unsafeFlags`**, importable por cualquier paquete Swift como `MandaLemon` mediante `.package(path: ...)`).
- Aceleración automática en los núcleos de alto rendimiento de Apple Silicon vía `dispatch_apply_f` (GCD).
- Almacén compartido de modelos en `~/Library/Application Support/TinyASR/models` (~42 MB descomprimidos para `en-es-it-pt`, `silero_vad.onnx`, `tinylid.bin` y `tinypar.tpar`) para no duplicarlos entre aplicaciones.
- Soporte completo de transcripción de archivos con ventana deslizante de RAM constante, compensación automática de silencio inicial (Issue #107), decodificación nativa `AVAudioFile` + fallback `ffmpeg` para `.opus`/`.ogg`, y exportación a texto plano, timestamps `[mm:ss]` y subtítulos `.srt`.

## Requisitos

- macOS 13.0+ en Apple Silicon (M1 / M2 / M3 / M4 / M5)
- Swift 6 (Xcode o Command Line Tools)
- Rust (`cargo`) para compilar `libtinyasr.a` la primera vez

## Compilación e instalación desde cero

```bash
# 1. Clonar TinyASR (sparse checkout con el pack en-es-it-pt) y compilar CTinyASR.xcframework
./TinyASRSwift/scripts/build_xcframework.sh

# 2. Copiar los modelos compartidos a ~/Library/Application Support/TinyASR/models
./TinyASRSwift/scripts/install_shared_models.sh

# 3. Ejecutar las pruebas (Swift 6, warnings como errores)
./TinyASRSwift/scripts/run_tests.sh
./MyVoice/scripts/run_tests.sh

# 4. Compilar, firmar e instalar /Applications/MyVoice.app
./MyVoice/scripts/bundle_app.sh --install
open /Applications/MyVoice.app
```

### Firma local para conservar permisos entre recompilaciones
Si creas un certificado autofirmado de firma de código en **Acceso a Llaveros** llamado `My-Voice Local Dev` (o `TinyDictate Local Dev`) y lo marcas como *Confiar siempre*, `MyVoice/scripts/bundle_app.sh` lo detectará automáticamente para que macOS conserve los permisos de Accesibilidad y Micrófono tras cada actualización.

## Licencia

Distribuido bajo licencia **Apache License 2.0** (ver [LICENSE](LICENSE) y [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
