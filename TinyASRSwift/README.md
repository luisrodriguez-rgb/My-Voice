# TinyASRSwift

Paquete **Swift 6** (macOS 13+, Apple Silicon) que envuelve la librería nativa en Rust [`tinyasr`](https://github.com/dkaraush/tinyasr) (Apache-2.0) sin dependencias externas y con paralelismo nativo mediante Apple GCD (`dispatch_apply_f`) en los núcleos de alto rendimiento.

Diseñado como motor compartido para cualquier app macOS:
1. **Dictado en vivo (`TinyASRSession`):** streaming con *Context Biasing* (diccionario personal + contexto de pantalla).
2. **Transcripción de archivos (`TinyASRFileTranscriber`):** inferencia con ventana deslizante (probado con clases de 73 min / 354.6 MB a 65.7× RT; el audio decodificado se carga completo en RAM, ~230 MB por hora), autodetección de idioma (`TinyASRLanguageDetector`), compensación automática de silencio inicial, decodificación nativa `AVAudioFile` (incluye `.mp4` y, en macOS recientes, `.opus`/`.ogg`) con `ffmpeg` como alternativa para WebM y MKV, y exportación a texto plano, timestamps `[mm:ss]` y `.srt`.

## Estructura

- `Frameworks/CTinyASR.xcframework`: librería estática `libtinyasr.a` + headers `tinyasr.h` / `tinylid.h` (cero `unsafeFlags`, importable directamente con `.package(path: ...)`).
- `Sources/CTinyASRBridge/`: puente mínimo en C11 para `dispatch_apply_f` (GCD), detección de P-cores (`hw.perflevel0.physicalcpu`) y reloj monotónico (`CLOCK_UPTIME_RAW`).
- `Sources/TinyASRSwift/`: API Swift 6 `Sendable` (`TinyASRModel`, `TinyASRLanguageDetector`, `TinyASRFileTranscriber`, `TinyASRSession`, `TinyASRModelStore`, `TinyASRFormatter`).

## Compilar y probar

```bash
# Recompilar el XCFramework desde Rust
./scripts/build_xcframework.sh

# Ejecutar pruebas (Swift 6, warnings como errores)
./scripts/run_tests.sh
```
