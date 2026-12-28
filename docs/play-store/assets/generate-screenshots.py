"""Arma las capturas de la ficha de Play (1080x1920) desde screenshots/raw.

Uso: python generate-screenshots.py [carpeta_destino]   (necesita Pillow)
Mismo lenguaje que la web: líneas de cancha de fondo, sin halos y sin
mayúsculas. Recorta la barra de estado, la de navegación y el borde del celu; el fondo y
las tipografías son los de la app.
"""
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

AQUI = Path(__file__).resolve().parent
FUENTES = AQUI.parents[2] / "app" / "assets" / "fonts"
DESTINO = Path(sys.argv[1]) if len(sys.argv) > 1 else AQUI / "screenshots"
W, H = 1080, 1920
FONDO, ACENTO = (13, 20, 30), (255, 107, 26)

# archivo, titular en tinta, titular en acento, subtítulo
CAPTURAS = [
    ("01-mapa", "Encontrá", "tu cancha", "Canchas de básquet cerca tuyo, en el mapa"),
    ("02-cancha", "Cada cancha", "tiene su rey", "Descubrí quién la domina esta temporada"),
    ("03-lista", "Elegí", "dónde jugar", "Fotos, superficie, horarios e iluminación"),
    ("04-pickup", "Armá", "tu partido", "Formato, puntos y equipos en segundos"),
]


def fuente(patron, tam, peso=None):
    f = ImageFont.truetype(str(next(FUENTES.rglob(patron))), tam)
    if peso:
        ejes = f.get_variation_axes()
        f.set_variation_by_axes([
            peso if a["maximum"] >= 400 and a["minimum"] >= 100 else a["default"]
            for a in ejes
        ])
    return f


def armar(nombre, tinta, acento, sub):
    lienzo = Image.new("RGB", (W, H), FONDO)
    d = ImageDraw.Draw(lienzo)
    # Media cancha vista desde arriba: llave, tiro libre y triple.
    linea = (34, 44, 58)
    d.rectangle((W / 2 - 190, -10, W / 2 + 190, 300), outline=linea, width=5)
    d.ellipse((W / 2 - 190, 110, W / 2 + 190, 490), outline=linea, width=5)
    d.ellipse((W / 2 - 620, -760, W / 2 + 620, 480), outline=linea, width=5)

    tit = fuente("Anton*.ttf", 92)
    ancho = d.textlength(tinta + " ", tit) + d.textlength(acento, tit)
    if ancho > W - 120:
        tit = fuente("Anton*.ttf", int(92 * (W - 120) / ancho))
        ancho = d.textlength(tinta + " ", tit) + d.textlength(acento, tit)
    x = (W - ancho) / 2
    d.text((x, 200), tinta, "white", tit, anchor="ls")
    d.text((x + d.textlength(tinta + " ", tit), 200), acento, ACENTO, tit, anchor="ls")
    d.text((W / 2, 275), sub, (196, 202, 212), fuente("Archivo*.ttf", 44, 500), anchor="ms")

    cruda = Image.open(AQUI / "screenshots" / "raw" / f"{nombre}.png").convert("RGB")
    cruda = cruda.crop((16, 110, 1064, 2195))
    w = 880
    cruda = cruda.resize((w, round(w * cruda.height / cruda.width)), Image.LANCZOS)
    x, y = (W - w) // 2, 350
    mascara = Image.new("L", cruda.size, 0)
    ImageDraw.Draw(mascara).rounded_rectangle((0, 0, w - 1, cruda.height), 48, fill=255)
    lienzo.paste(cruda, (x, y), mascara)
    d.rounded_rectangle((x, y, x + w, y + cruda.height), 48, outline=(70, 80, 98), width=4)
    lienzo.save(DESTINO / f"{nombre}.png", optimize=True)


for c in CAPTURAS:
    armar(*c)
