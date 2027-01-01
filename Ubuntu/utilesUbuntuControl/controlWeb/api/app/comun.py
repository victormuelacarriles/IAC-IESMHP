"""Lo que comparten los módulos: el centro (simulado o real), las sesiones y el registro."""
import logging
import os
import sys

from fastapi import HTTPException, Request

from .sesiones import GALLETA, Intentos, Sesiones
from .tipos import Persona

logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(asctime)s %(message)s")
registro = logging.getLogger("controlweb")

MODO = os.environ.get("CW_MODO", "")
if MODO != "simulacion":
    sys.exit(f"CW_MODO={MODO!r}: de momento solo existe «simulacion».")

from .simulacion import Simulacion  # noqa: E402

centro = Simulacion()
sesiones = Sesiones()
intentos = Intentos()


def ip_de(peticion: Request) -> str:
    return peticion.client.host if peticion.client else "?"


def identificado(peticion: Request) -> Persona:
    persona = sesiones.busca(peticion.cookies.get(GALLETA))
    if not persona:
        raise HTTPException(401, "Tienes que identificarte.")
    return persona


def aulas_de(persona: Persona) -> list[str]:
    """Un profesor maneja las aulas donde tiene equipo; un alumno, ninguna."""
    if persona.tipo != "P":
        return []
    return list(dict.fromkeys(centro.equipos[e].aula for e in persona.equipos))


def equipos_de(persona: Persona) -> list[str]:
    """Equipos que puede ver y encender. Todo permiso pasa por aquí."""
    aulas = aulas_de(persona)
    return [e.id for e in centro.equipos.values() if e.id in persona.equipos or e.aula in aulas]
