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
#  Sin dependencias que instalar: python3-pil viene en el Live de 26.04.
#  Uso:    python3 -I 1e-ConvierteWebp.py <entrada.png> <salida.webp> [miniatura.webp]
#  Salida: código 0 e imprime el tamaño; distinto de 0 si no se pudo convertir.
# =============================================================================
import io
import sys

from PIL import Image

CALIDAD = 75
MINIATURA = (480, 480)   # como mucho; mantiene la proporción
CALIDAD_MINIATURA = 60

entrada, salida = sys.argv[1], sys.argv[2]
with Image.open(entrada) as original:
    imagen = original.convert("RGB")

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
