"""Quién hay en cada equipo encendido. Lo pregunta al agente, y solo mientras lo esté mirando un profesor."""
import asyncio
import json
import logging
import os
import time

from .tablero import ENCENDIDO, LISTO

registro = logging.getLogger("controlweb")
RUTA = os.environ.get("CW_AGENTE", "/run/agente/socket")
MIRA = 2                           # s entre vueltas
CADA = 30                          # s entre consultas a un mismo equipo
REINTENTA = 10                     # s tras un fallo de conexión: recién arrancado, el SSH tarda un poco
REINTENTA_LUEGO = 600              # s si no nos deja entrar: insistir haría que el equipo nos penalizase
LOCALES = set(os.environ.get("CW_CUENTAS_LOCALES", "").lower().split())
FALLOS = 3                         # seguidos sin conexión para decirlo
TEXTOS = {
    "permiso": "no deja entrar a la web",
    "clave": "ha cambiado su clave SSH (¿se ha reinstalado?)",
    "conexion": "no responde por SSH",
    "respuesta": "no ha respondido lo esperado",
    "agente": "el servicio que entra en los equipos no funciona",
    "peticion": "el servicio que entra en los equipos ha rechazado la petición",
}


async def pide(orden: str, equipo: str, **mas) -> dict:
    """Una petición al agente (agente.py). Si algo va mal, {"error": ...}."""
    try:
        async with asyncio.timeout(90):
            lee, escribe = await asyncio.open_unix_connection(RUTA, limit=2**21)
            try:
                escribe.write(json.dumps({"orden": orden, "equipo": equipo, **mas}).encode() + b"\n")
                return json.loads(await lee.readline())
            finally:
                escribe.close()
    except (OSError, TimeoutError, ValueError, AttributeError):
        return {"error": "agente"}


def borrable(usuario: str, persona) -> bool:
    """Si se puede borrar su perfil. «persona» es None si no está en la lista: se permite, pero la web avisa."""
    return (persona is None or persona.tipo == "A") and usuario not in LOCALES


def solo_de(ficha: dict, usuario: str) -> dict:
    """La ficha que puede ver un alumno: de los demás, solo cuántos tienen la sesión abierta."""
    suyos = [p for p in ficha.get("programas", []) if p["usuario"] in (None, usuario)]
    otros = [p for p in ficha.get("programas", []) if p["usuario"] not in (None, usuario)]
    if otros:
        suyos.append({"nombre": "De otros usuarios", "usuario": "", "memoria": sum(p["memoria"] for p in otros),
                      "cpu": sum(p["cpu"] for p in otros)})
    return ficha | {"sesiones": [s for s in ficha["sesiones"] if s["usuario"] == usuario],
                    "perfiles": [p for p in ficha["perfiles"] if p["usuario"] == usuario],
                    "otros": len({s["usuario"] for s in ficha["sesiones"]} - {usuario})
                    } | ({"programas": sorted(suyos, key=lambda p: -p["memoria"])} if "programas" in ficha else {})


class Gente:
    def __init__(self, maquinas, directorio):
        self._maquinas, self._tablero, self._directorio = maquinas, maquinas.tablero, directorio
        self._siguiente: dict[str, float] = {}         # cuándo toca volver a preguntar
        self._fallos: dict[str, int] = {}
        self._tareas: dict[str, asyncio.Task] = {}

    def con_nombre(self, gente: list[dict]) -> list[dict]:
        personas = self._directorio.personas
        return [{"usuario": g["usuario"], "nombre": personas[g["usuario"]].corto if g["usuario"] in personas else "",
                 "como": g["como"]} for g in gente]

    def con_nombres(self, ficha: dict) -> dict:
        """La ficha con el nombre de cada persona; «perfiles», solo los de quien no tiene sesión."""
        personas = self._directorio.personas

        def nombra(usuario: str) -> dict:
            p = personas.get(usuario)
            return {"usuario": usuario, "nombre": p.corto if p else "", "en_lista": bool(p), "borrable": borrable(usuario, p)}
        con_sesion = {s["usuario"] for s in ficha["sesiones"]}
        return ficha | {"sesiones": [s | nombra(s["usuario"]) for s in ficha["sesiones"]],
                        "perfiles": [nombra(u) for u in ficha["perfiles"] if u not in con_sesion]}

    def apunta_ficha(self, equipo: str, ficha: dict):
        """La ficha también dice quién hay: se aprovecha para la tarjeta."""
        como: dict[str, set[str]] = {u: set() for u in ficha["perfiles"]}
        for s in ficha["sesiones"]:
            como.setdefault(s["usuario"], set()).add(s["como"])
        self.apunta(equipo, {"gente": [{"usuario": u, "como": sorted(c)} for u, c in sorted(como.items())]})

    def _encendido(self, equipo: str) -> bool:
        return self._tablero.estado(equipo) in (ENCENDIDO, LISTO)

    def apunta(self, equipo: str, r: dict):
        """Guarda la respuesta de un equipo y decide cuándo volver a preguntar."""
        if not self._tablero.existe(equipo) or not self._encendido(equipo):
            return
        espera, error = CADA, r.get("error")
        if not error:
            self._fallos.pop(equipo, None)
            self._tablero.pon_gente(equipo, {"gente": self.con_nombre(r["gente"])})
        else:
            self._fallos[equipo] = n = self._fallos.get(equipo, 0) + 1
            if error == "conexion" and n < FALLOS:
                espera = REINTENTA
            else:
                self._tablero.pon_gente(equipo, {"aviso": TEXTOS.get(error, error)})
                if error in ("permiso", "clave"):
                    espera = REINTENTA_LUEGO
        self._siguiente[equipo] = time.monotonic() + espera

    async def _pregunta(self, equipo: str):
        try:
            self.apunta(equipo, await self._maquinas.consulta(equipo))
        except Exception:
            registro.exception("GENTE fallo al consultar %s", equipo)
            self._siguiente[equipo] = time.monotonic() + CADA
        finally:
            self._tareas.pop(equipo, None)

    def vuelta(self):
        """Lanza las consultas que tocan y olvida lo que ya no vale."""
        mirados = self._tablero.mirados()
        ahora = time.monotonic()
        for equipo in self._tablero.equipos():
            if not self._encendido(equipo):
                self._olvida(equipo)
            elif equipo in mirados:
                if equipo not in self._tareas and ahora >= self._siguiente.get(equipo, 0):
                    self._tareas[equipo] = asyncio.create_task(self._pregunta(equipo))
            elif "aviso" not in (self._tablero.gente(equipo) or {}) and ahora > self._siguiente.get(equipo, 0) + CADA:
                self._olvida(equipo)                   # nadie lo mira: mejor nada que un dato viejo

    def _olvida(self, equipo: str):
        self._siguiente.pop(equipo, None)
        self._fallos.pop(equipo, None)
        self._tablero.pon_gente(equipo, None)

    async def vigila(self):
        while True:
            self.vuelta()
            await asyncio.sleep(MIRA)
