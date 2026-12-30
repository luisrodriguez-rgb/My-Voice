# My-Voice (Rumbo 1)

App nativa ultra-ligera de **dictado global 100% offline para macOS** (barra de menú, Swift 6 + `TinyASRSwift`, **~1.9 MB**).

## Cómo funciona
1. Coloca el cursor en **cualquier aplicación** (WhatsApp, navegador, Antigravity, VS Code, correo, Notion...).
2. Oprime **`⌘ Izquierdo + ⌘ Derecho` a la vez** (por defecto) para empezar a hablar. Aparecerá una píldora flotante translúcida sin robarte el foco.
3. Oprime **`⌘ + ⌘`** de nuevo para insertar el texto directo donde está el cursor (o **`Esc`** para cancelar).
4. En **Preferencias → General** puedes elegir entre 5 modos globales:
   - **`⌘ + ⌘`** — Ambos Command a la vez (por defecto, cero conflictos).
   - **`⌥ + ⌥`** — Ambos Option a la vez.
   - **`⌥ Der ×2`** — Doble toque rápido en Option derecho (una sola mano).
   - **`Mantener ⌥ Der`** — Push-to-Talk (mantienes presionado mientras hablas, sueltas y pega).
   - **`⌃⌥Espacio`** — Atajo clásico Carbon.
5. Activa **"Abrir automáticamente al iniciar sesión"** en Preferencias → General para no volver a abrirla manualmente.
6. En **Preferencias → Diccionario** agrega nombres propios y términos técnicos (*MandaLemon, My-Sound, Bun, Antigravity...*) para que TinyASR los priorice mediante Context Biasing.

## Evitar que macOS pida permiso al recompilar
Si creas un certificado local autofirmado de firma de código en **Acceso a Llaveros** llamado `My-Voice Local Dev` (Certificado → Crear un certificado → Tipo: Firma de código), `scripts/bundle_app.sh` lo detectará automáticamente y macOS conservará tus permisos de Accesibilidad y Micrófono entre recompilaciones.

## Compilar, probar e instalar

```bash
# Pruebas (Swift 6, warnings como errores)
./scripts/run_tests.sh

# Empaquetar e instalar en /Applications/MyVoice.app
./scripts/bundle_app.sh --install
```

Usa los modelos compartidos en `~/Library/Application Support/TinyASR/models` (sin duplicarlos dentro del `.app`).
