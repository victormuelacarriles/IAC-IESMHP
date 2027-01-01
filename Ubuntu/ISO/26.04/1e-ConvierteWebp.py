#!/usr/bin/env python3
# =============================================================================
#  1e-ConvierteWebp.py  —  pasa una captura PNG a WebP ocupando lo mínimo
#
#  Lo usa 1e-ModoRDPcapturas.sh con cada captura. Genera las dos variantes de WebP
#  y guarda la que menos ocupe:
#    - sin pérdida: gana con ventanas y texto sobre fondos lisos;
#    - con pérdida (calidad CALIDAD): gana con fotos, vídeo y degradados.
#  Con pantallas de 1920x1080 salen unos 45-130 KB en la mayoría de los casos,
#  frente a los 200-2600 KB del PNG, y tarda menos de 1 s.
#
#  Con un tercer argumento guarda además una miniatura (unos pocos KB) para el
#  mosaico del visor del profesor (1f-Visor.html).
#
#  Con un cuarto argumento no guarda capturas repetidas. En esa carpeta deja, para comparar,
#  la última guardada (ultima.png) y la del último cambio de verdad (base.png):
#    - igual que la última                       → no guarda nada, código 3;
#    - solo cambia algo diminuto (reloj, cursor) → una por minuto: código 4, o 3 si no toca;
#    - lo demás                                  → guarda, código 0.
#  Lo diminuto se mide contra base.png: si se escribe poco a poco, se acumula y acaba contando.
#  Con la carpeta vacía siempre guarda.
#
#  Sin dependencias que instalar: python3-pil viene en el Live de 26.04.
#  Uso:    python3 -I 1e-ConvierteWebp.py <entrada.png> <salida.webp> [miniatura.webp [comparar/]]
#  Salida: código 0 (3 o 4, arriba) e imprime el tamaño; otro si no se pudo convertir.
# =============================================================================
import io
import os
import shutil
import sys
import time

from PIL import Image, ImageChops

CALIDAD = 75
MINIATURA = (480, 480)   # como mucho; mantiene la proporción
CALIDAD_MINIATURA = 60
RUIDO = 16               # diferencia de color (0-255) que no cuenta como cambio
DIMINUTO = 7000          # cambio diminuto: menos de 1 de cada tantos píxeles (300 en 1920x1080)
CADA_DIMINUTO = 60       # segundos entre capturas si solo hay cambios diminutos


def cambiados(imagen, fichero):
    """Píxeles distintos de los de <fichero>; todos si no se puede comparar."""
    try:
        with Image.open(fichero) as anterior:
            if anterior.size != imagen.size:
                raise OSError
            r, g, b = ImageChops.difference(imagen, anterior.convert("RGB")).split()
    except OSError:
        return imagen.width * imagen.height
    return sum(ImageChops.lighter(ImageChops.lighter(r, g), b).histogram()[RUIDO + 1:])


entrada, salida = sys.argv[1], sys.argv[2]
with Image.open(entrada) as original:
    imagen = original.convert("RGB")

codigo = 0
if len(sys.argv) > 4:
    ultima, base = (os.path.join(sys.argv[4], f) for f in ("ultima.png", "base.png"))
    if cambiados(imagen, base) < imagen.width * imagen.height / DIMINUTO:
        codigo = 4
        if not cambiados(imagen, ultima) or 0 <= time.time() - os.stat(ultima).st_mtime < CADA_DIMINUTO:
            sys.exit(3)

variantes = []
for opciones in ({"lossless": True}, {"quality": CALIDAD}):
    memoria = io.BytesIO()
    imagen.save(memoria, format="WEBP", **opciones)
    variantes.append(memoria.getvalue())

mejor = min(variantes, key=len)
with open(salida, "wb") as f:
    f.write(mejor)

if len(sys.argv) > 3:
    imagen.thumbnail(MINIATURA)
    imagen.save(sys.argv[3], format="WEBP", quality=CALIDAD_MINIATURA)
print("%d KB" % (len(mejor) // 1024))

if len(sys.argv) > 4:
    os.replace(entrada, ultima)
    os.utime(ultima)
    if codigo == 0:
        shutil.copyfile(ultima, base)
sys.exit(codigo)
