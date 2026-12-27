# Assets gráficos de Play Store — 1of1

## ✅ Listos

- **`icon-512.png`** — ícono de la ficha (512×512).
- **`feature-graphic-1024x500.png`** — banner de la ficha (1024×500).

Ambos generados a partir del branding real de la app (`assets/branding/icon_foreground.png`
+ tipografía Jost) con `generate-icon.ps1` / `generate-feature-graphic.ps1`. Si
cambia el logo o los colores de marca, corré esos scripts de nuevo.

- **`screenshots/01…04.png`** — capturas de la ficha (1080×1920). En Play van así:
  mapa, detalle de cancha, crear pickup (04) y lista de canchas (03).

### Rehacer las capturas

1. Con el celu conectado por USB, sacá la captura de cada pantalla
   (`adb exec-out screencap -p`) y guardala en `screenshots/raw/` con el mismo
   nombre que la final.
2. Corré `python generate-screenshots.py` (necesita Pillow). Los titulares están
   al principio del script.

Cuidados: que en el mapa **no se vea el punto de tu ubicación**, y no usar la
pestaña Social (los logos de la NBA son marca registrada).
