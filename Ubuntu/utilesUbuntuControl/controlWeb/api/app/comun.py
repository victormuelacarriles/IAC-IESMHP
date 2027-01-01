"""Lo que comparten los módulos: usuarios, equipos, sesiones y registro."""
import asyncio
import logging
import os
import sys

from fastapi import HTTPException, Request

from .sesiones import GALLETA, Intentos, Sesiones
from .tipos import Persona

logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(asctime)s %(message)s")
registro = logging.getLogger("controlweb")
RECARGA = 60                       # s entre miradas a los ficheros de datos

_usuarios, _reales = os.environ.get("CW_USUARIOS", ""), os.environ.get("CW_EQUIPOS_REALES", "")
if _usuarios == "reales":
    from .real import Directorio
elif _usuarios == "simulados":
    from .simulacion import Directorio
else:
    sys.exit(f"CW_USUARIOS={_usuarios!r}: tiene que ser «reales» o «simulados».")
if _reales and _usuarios != "reales":
    sys.exit("CW_EQUIPOS_REALES necesita CW_USUARIOS=reales: nadie debe encender equipos con una cuenta inventada.")
from .gente import Gente  # noqa: E402
from .maquinas import Maquinas  # noqa: E402


def _avisa(avisos: list[str] | None):
    if avisos is not None:
        registro.info("DATOS leídos: %d usuarios, %d equipos", len(directorio.personas), len(directorio.equipos))
        for a in avisos:
            registro.warning("DATOS %s", a)


directorio = Directorio()
_avisa(directorio.recarga())
maquinas = Maquinas(directorio.equipos, _reales)
registro.info("EQUIPOS reales: %s", " ".join(maquinas.reales) or "ninguno")
gente = Gente(maquinas, directorio)
sesiones = Sesiones()
intentos = Intentos()
# Mientras está en pruebas, solo entran estos usuarios. Vacío = todos los de la lista.
SOLO = set(os.environ.get("CW_SOLO_USUARIOS", "").lower().split())


async def vigila_datos():
    """Aplica los cambios de los ficheros sin reiniciar. Si están mal, sigue con lo que tenía."""
    ultimo = ""
    while True:
        await asyncio.sleep(RECARGA)
        try:
            avisos = directorio.recarga()
            if avisos is not None:
                maquinas.ajusta(directorio.equipos)
                _avisa(avisos)
            ultimo = ""
        except Exception as e:
            if str(e) != ultimo:
                registro.error("DATOS no se pueden leer; se sigue con los anteriores: %s", e)
            ultimo = str(e)


def ip_de(peticion: Request) -> str:
    return peticion.client.host if peticion.client else "?"


def persona_de(galleta: str | None) -> Persona | None:
    """Quién es, con sus datos de ahora: si lo quitan de la lista, deja de poder entrar."""
    return directorio.personas.get(sesiones.busca(galleta) or "")


def identificado(peticion: Request) -> Persona:
    persona = persona_de(peticion.cookies.get(GALLETA))
    if not persona:
        raise HTTPException(401, "Tienes que identificarte.")
    return persona


def aulas_de(persona: Persona) -> list[str]:
    """Un profesor maneja las aulas donde tiene equipo; un alumno, ninguna."""
    if persona.tipo != "P":
        return []
    return list(dict.fromkeys(e.rsplit("-", 1)[0] for e in persona.equipos))


def equipos_de(persona: Persona) -> list[str]:
    """Equipos que puede ver y encender. Todo permiso pasa por aquí."""
    aulas = aulas_de(persona)
    return [e.id for e in directorio.equipos.values() if e.id in persona.equipos or e.aula in aulas]


def equipos_a_cargo(persona: Persona) -> list[str]:
    """Equipos que puede apagar y de los que puede saber quién hay: los de sus aulas, si es profesor."""
    aulas = aulas_de(persona)
    return [e.id for e in directorio.equipos.values() if e.aula in aulas]
