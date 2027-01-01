# MyVoice (macOS)

App nativa ultra-ligera de **dictado global 100% offline para macOS** (barra de menú, Swift 6 + `TinyASRSwift`, **2.5 MB**).

## Características clave

- **5 activadores globales:** `⌘ + ⌘` (por defecto), `⌥ + ⌥`, `⌥ Der ×2`, **Mantener `⌥ Der` (Push-to-Talk)** y `⌃⌥Espacio`.
- **HUD cápsula con 3 estilos:** **Traslúcido (Apple Glass)**, **Oscuro (Titanio)** y **Claro (Porcelana)**, con **6 barras duales animadas a 60 fps**, modo **mini-píldora compacta**, posición personalizable (**Abajo**, **Arriba bajo el notch**, **Seguir al cursor** o **arrastrar y recordar**), y alerta automática si el micrófono está mudo (`> 3.2 s`) o se desconecta.
- **Context Biasing + espaciado inteligente:** combina tu diccionario personal con el título de la ventana y hasta 500 caracteres previos al cursor (saltando contraseñas). Si desactivas el contexto automático, solo lee el carácter anterior al cursor para decidir el espacio.
- **Anti-Bluetooth HFP + micro-sonidos propios + respuesta háptica en trackpad.**
- **Almacén compartido:** usa los modelos en `~/Library/Application Support/TinyASR/models` (sin duplicarlos dentro del `.app`).

## Compilar, probar e instalar

```bash
# Pruebas (Swift 6, warnings como errores)
./scripts/run_tests.sh

# Empaquetar e instalar en /Applications/MyVoice.app
./scripts/bundle_app.sh --install

# Crear un DMG con los modelos incluidos
./scripts/package_dmg.sh
```

Para conservar los permisos de Accesibilidad y Micrófono entre recompilaciones, crea un certificado autofirmado de firma de código llamado `My-Voice Local Dev` en **Acceso a Llaveros** y márcalo como *Confiar siempre*; `scripts/bundle_app.sh` lo detecta automáticamente.
