"""El agente: lo único que entra como root en los equipos del aula. Corre en su propio contenedor.

Tiene la clave SSH; la web no la ve. Atiende por un socket y solo entiende las órdenes de ORDENES, sobre
equipos de macs.csv. Lo que ejecuta en el equipo es siempre equipo.py.

Una petición por conexión, una línea JSON de ida y otra de vuelta:
  {"orden": "consulta", "equipo": "IABD-05"}
  {"orden": "ficha", "equipo": "IABD-05", "completa": true}
  {"orden": "carpetas", "equipo": "IABD-05", "usuario": "smrv08"}
  {"orden": "borra", "equipo": "IABD-05", "usuario": "smrv08"}      nunca a un profesor de DATOS_USUARIOS
  {"orden": "apaga"|"reinicia", "equipo": "IABD-05", "avisados": ["smrv08"], "forzar": false}
  -> {"gente": [{"usuario": "smrv08", "como": ["RDP"]}], "resultado": "hecho|ocupado|negado", "detalle": "", "forzable": true}
     (al borrar, también «acabado» e «incompleto»)
  -> {"ficha": {...}} o {"carpetas": {...}}  (ver equipo.py)
  -> {"error": "permiso|clave|conexion|respuesta|peticion"}
"""
import asyncio
import json
import logging
import os
import re
import shlex
import sys
from pathlib import Path

from .real import lee_equipos, lee_filas

logging.basicConfig(stream=sys.stdout, level=logging.INFO, format="%(asctime)s %(message)s")
registro = logging.getLogger("agente")

GUION = Path(__file__).with_name("equipo.py").read_bytes()
ORDENES = ("consulta", "ficha", "carpetas", "apaga", "reinicia", "borra")
COMO = {"local", "RDP", "SSH", "abierta"}
A_LA_VEZ = 10
TOPE, TOPES = 20, {"carpetas": 60, "borra": 75}     # s por equipo. «gente.pide» espera 90
MAXIMO = 500_000                   # bytes de respuesta: lo que dice un equipo no es de fiar
# La conexión se queda abierta entre consultas: así el equipo apunta una entrada de root, no una cada 30 s.
OPCIONES = ["-F", "/dev/null", "-i", os.environ.get("CW_CLAVE", "/clave"), "-T",
            *(x for o in ("IdentitiesOnly=yes", "BatchMode=yes", "ConnectTimeout=4", "LogLevel=ERROR",
                          "StrictHostKeyChecking=accept-new", "UserKnownHostsFile=/tmp/known_hosts",
                          "ServerAliveInterval=5", "ServerAliveCountMax=3",
                          "ControlMaster=auto", "ControlPath=/tmp/%C", "ControlPersist=60") for x in ("-o", o))]
SIN_ESPACIOS = re.compile(r"[^\s\x00-\x1f]{1,64}")
DEL_CENTRO = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")


def _usuario(x) -> str:
    return str(x)[:64]


def _carpeta(c: dict, nivel: int = 0) -> dict:
    return {"nombre": str(c["nombre"])[:255], "tam": int(c["tam"]), "otras": int(c.get("otras", 0)),
            "tam_otras": int(c.get("tam_otras", 0)), "sueltos": int(c.get("sueltos", 0)),
            "hijas": [_carpeta(h, nivel + 1) for h in c.get("hijas", [])] if nivel < 4 else []}


def interpreta(salida: str, locales: set[str]) -> dict:
    """Lo que dice equipo.py. Una cuenta local solo cuenta si tiene sesión: su perfil está en todos los equipos."""
    d: dict = {}
    for linea in salida.splitlines():
        try:
            d |= json.loads(linea)
        except (ValueError, TypeError):
            pass                                            # cortada, o un aviso de otro programa
    if not (d.get("fin") or d.get("orden")):                # tras la orden puede cortarse la conexión
        return {"error": "respuesta"}
    r: dict = {}
    try:
        if "gente" in d:
            r["gente"] = [{"usuario": _usuario(g["usuario"]), "como": sorted(COMO & set(g["como"]))} for g in d["gente"]
                          if g["como"] or g["usuario"] not in locales]
        if "ficha" in d:
            f = r["ficha"] = dict(d["ficha"])
            f["sesiones"] = [s | {"usuario": _usuario(s["usuario"])} for s in f["sesiones"] if s["como"] in COMO]
            f["perfiles"] = [_usuario(u) for u in f["perfiles"] if u not in locales]
        if "carpetas" in d:
            r["carpetas"] = _carpeta(d["carpetas"]) if d["carpetas"] else None
            r["motivo"] = str(d.get("motivo", ""))[:20]
            r["reciente"] = None if d.get("reciente") is None else int(d["reciente"])
    except (KeyError, TypeError, ValueError, AttributeError):
        return {"error": "respuesta"}
    if d.get("resultado") in ("ocupado", "negado", "hecho"):
        r["resultado"] = d["resultado"]
    elif d.get("orden"):
        r["resultado"] = "hecho"
    if r.get("resultado") == "negado":
        r |= {"detalle": str(d.get("detalle", ""))[:200].strip(), "forzable": d.get("forzable") is True}
    r |= {k: d[k] is True for k in ("acabado", "incompleto") if k in d}
    return r


class Agente:
    def __init__(self):
        datos = Path(os.environ.get("CW_DATOS", "/datos"))
        self._macs, self._usuarios = datos / "macs.csv", datos / "Ubuntu/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py"
        self._aulas = dict(par.split("=") for par in os.environ["CW_AULAS"].split())
        self._locales = set(os.environ.get("CW_CUENTAS_LOCALES", "").lower().split())
        self._turno = asyncio.Semaphore(A_LA_VEZ)

    async def _ssh(self, *argumentos: str, entrada: bytes | None = None, tope: int = TOPE) -> tuple[int, str, str]:
        p = await asyncio.create_subprocess_exec(
            "ssh", *OPCIONES, *argumentos, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        try:
            async with asyncio.timeout(tope):
                salida, error = await p.communicate(entrada)
        except TimeoutError:
            p.kill()
            await p.wait()
            return 255, "", "tiempo agotado"
        return p.returncode or 0, salida[:MAXIMO].decode("utf-8", "replace"), error.decode("utf-8", "replace")

    def _borrable(self, usuario: str) -> bool:
        """Ni profesores ni cuentas de la imagen. Lo comprueba también la web; aquí se repite: un perfil borrado no se recupera."""
        profesores = {f[0].strip().lower() for f in lee_filas(self._usuarios.read_text(encoding="utf-8"))
                      if f[5].strip().upper() == "P"}
        if not profesores:
            raise ValueError("la lista de usuarios no tiene profesores: algo va mal")
        return usuario not in profesores | self._locales

    async def atiende(self, peticion: dict) -> dict:
        orden, equipo = peticion.get("orden"), peticion.get("equipo")
        avisados = peticion.get("avisados", [])
        if orden not in ORDENES or not isinstance(avisados, list) or not all(isinstance(u, str) and SIN_ESPACIOS.fullmatch(u) for u in avisados):
            return {"error": "peticion"}
        usuario = peticion.get("usuario")
        if orden in ("carpetas", "borra") and not (isinstance(usuario, str) and SIN_ESPACIOS.fullmatch(usuario)):
            return {"error": "peticion"}
        equipos = lee_equipos(self._macs.read_text(encoding="utf-8"), self._aulas)
        if equipo not in equipos:
            return {"error": "peticion"}
        if orden == "borra" and not (DEL_CENTRO.fullmatch(usuario) and self._borrable(usuario)):
            registro.warning("BORRA denegado en %s: %s es profesor o una cuenta del equipo", equipo, usuario)
            return {"error": "peticion"}
        destino = f"root@{equipos[equipo][0]}"
        accion = orden in ("apaga", "reinicia")
        forzar = accion and peticion.get("forzar") is True
        envio = {"orden": orden} | ({"avisados": avisados, "forzar": forzar} if accion else
                                    {"completa": peticion.get("completa") is True} if orden == "ficha" else
                                    {"usuario": usuario} if orden in ("carpetas", "borra") else {})
        async with self._turno:
            codigo, salida, error = await self._ssh(
                destino, shlex.join(["python3", "-I", "-", json.dumps(envio)]), entrada=GUION,
                tope=TOPES.get(orden, TOPE))
            r = interpreta(salida, self._locales)
            if "error" in r and codigo == 255:
                r["error"] = ("permiso" if "Permission denied" in error else
                              "clave" if "Host key verification failed" in error else "conexion")
            if orden == "borra":
                registro.info("BORRA %s de=%s: %s", equipo, usuario, {k: v for k, v in r.items() if k != "gente"})
            if accion:
                registro.info("%s%s %s: %s %s", orden.upper(), " forzando" if forzar else "", equipo,
                              r.get("resultado") or r.get("error"), r.get("detalle", ""))
                if r.get("resultado") == "hecho":
                    await self._ssh("-O", "exit", destino)
        if "error" in r and r["error"] != "conexion":
            registro.warning("%s %s: %s %s", orden, equipo, r["error"], " ".join(error.split())[-200:])
        return r

    async def conexion(self, lee: asyncio.StreamReader, escribe: asyncio.StreamWriter):
        try:
            async with asyncio.timeout(5):
                linea = await lee.readline()
            if not linea:
                return
            try:
                r = await self.atiende(json.loads(linea))
            except Exception:
                registro.exception("Petición fallida")
                r = {"error": "peticion"}
            escribe.write(json.dumps(r).encode() + b"\n")
            await escribe.drain()
        except (TimeoutError, OSError, ValueError):
            pass
        finally:
            escribe.close()


async def principal():
    ruta = Path(os.environ.get("CW_AGENTE", "/run/agente/socket"))
    ruta.unlink(missing_ok=True)
    os.umask(0o117)                # el socket, solo para root y el grupo de la web
    servidor = await asyncio.start_unix_server(Agente().conexion, ruta)
    os.umask(0o077)
    registro.info("Agente preparado")
    async with servidor:
        await servidor.serve_forever()


if __name__ == "__main__":
    asyncio.run(principal())
