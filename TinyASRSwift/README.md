# TinyASRSwift

Paquete Swift 6 (macOS 13+, Apple Silicon) que envuelve la librería nativa en Rust [`tinyasr`](https://github.com/dkaraush/tinyasr) (Apache-2.0) sin dependencias externas y con paralelismo nativo mediante Apple GCD (`dispatch_apply_f`) en los núcleos de alto rendimiento.

Diseñado como motor compartido para dos productos:
1. **Dictado Global Offline en macOS (Rumbo 1):** `TinyASRSession` en streaming con `Context Biasing` (diccionario personal).
2. **Transcripción de archivos en MandaLemon (Rumbo 2):** `TinyASRFileTranscriber` con ventana deslizante de RAM constante, detección automática de idioma (`TinyASRLanguageDetector`), compensación automática de silencio inicial (Issue #107), `AVAudioFile` nativo + fallback `ffmpeg` para `.opus`/`.ogg`, y exportación a texto plano, timestamps y `.srt`.

## Estructura

- `Frameworks/CTinyASR.xcframework`: librería estática `libtinyasr.a` + headers `tinyasr.h` / `tinylid.h` (cero `unsafeFlags`, importable directamente con `.package(path: ...)`).
- `Sources/CTinyASRBridge/`: puente mínimo en C para `dispatch_apply_f` (GCD), detección de P-cores (`hw.perflevel0.physicalcpu`) y reloj monotónico (`CLOCK_UPTIME_RAW`).
- `Sources/TinyASRSwift/`: API Swift 6 `Sendable`:
  - `TinyASRModel`
  - `TinyASRLanguageDetector`
  - `TinyASRFileTranscriber` + `TinyASRAudioDecoder`
  - `TinyASRSession`
  - `TinyASRModelStore` (directorio compartido `~/Library/Application Support/TinyASR/models`)
  - `TinyASRFormatter` (`.plainText`, `.timestamps`, `.srt`)

## Recompilar el XCFramework desde Rust

```bash
./scripts/build_xcframework.sh ../tinyasr
```

## Compilar y probar

```bash
./scripts/run_tests.sh
```
