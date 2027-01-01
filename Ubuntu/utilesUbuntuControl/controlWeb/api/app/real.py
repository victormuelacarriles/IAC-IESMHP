"""Usuarios y equipos del centro: los ficheros del repositorio y el Directorio Activo.

La contraseña se comprueba pidiendo un tique Kerberos con «kinit»: no viaja por la red. Se le pasa por
la entrada estándar (nunca en la línea de comandos) y el tique se queda en la memoria de ese proceso,
que termina enseguida. No hay otra vía: si Kerberos falla, no se prueba con LDAP sin cifrar.
"""
import ast
import csv
import os
import re
import subprocess
from pathlib import Path

from .tipos import Equipo, Persona, Rechazo

NO_VALE = Rechazo(401, "El usuario o la contraseña no son correctos.", "contraseña", cuenta=True)
NO_DISPONIBLE = "Ahora no se puede comprobar tu contraseña. Inténtalo dentro de unos minutos."
# Texto de kinit (en inglés, LC_ALL=C) -> qué se responde. El primero que aparezca.
RESPUESTAS = (
    ("Password incorrect", NO_VALE),
    ("Preauthentication failed", NO_VALE),
    ("not found in Kerberos database", NO_VALE),
    ("Password has expired", Rechazo(403, "Tu contraseña ha caducado. Cámbiala en un equipo del centro.", "caducada")),
    ("Password expired", Rechazo(403, "Tu contraseña ha caducado. Cámbiala en un equipo del centro.", "caducada")),
    ("credentials have been revoked", Rechazo(403, "Tu cuenta está bloqueada o desactivada. Avisa a tu profesor.", "bloqueada")),
    ("no support for encryption type", Rechazo(403, "Tu contraseña es muy antigua para esta web. Cámbiala en un equipo del centro.", "cifrado antiguo")),
    ("Clock skew", Rechazo(503, NO_DISPONIBLE, "la hora de la VM no coincide con la del AD")),
    ("Cannot contact any KDC", Rechazo(503, NO_DISPONIBLE, "ningún controlador responde")),
)


def lee_equipos(texto: str, aulas: dict[str, str]) -> dict[str, tuple[str, str]]:
    """macs.csv -> {equipo: (ip, mac)} de las aulas pedidas ({"SMRD": "10.0.32"}), por orden de nombre."""
    equipos = {}
    for fila in csv.reader(l for l in texto.splitlines() if not l.startswith("#")):
        campos = [c.strip() for c in fila]
        if len(campos) < 3 or not campos[2].isdigit():
            continue
        equipo = campos[1].upper()
        red = aulas.get(equipo.rsplit("-", 1)[0])
        if red:
            equipos[equipo] = (f"{red}.{campos[2]}", campos[0].lower())
    return dict(sorted(equipos.items()))


def lee_filas(texto: str) -> list[list[str]]:
    """Matriz DATOS_USUARIOS de EnciendeAlumno.py, sin ejecutar el fichero."""
    for nodo in ast.parse(texto).body:
        if isinstance(nodo, ast.Assign) and any(getattr(d, "id", "") == "DATOS_USUARIOS" for d in nodo.targets):
            return ast.literal_eval(nodo.value)
    raise ValueError("no está la matriz DATOS_USUARIOS")


def une(maquinas: dict[str, tuple[str, str]], filas: list[list[str]]) -> tuple[dict[str, Persona], dict[str, Equipo], list[str]]:
    """Personas, equipos y avisos. Un usuario puede estar en varias filas (un profesor con dos aulas)."""
    datos: dict[str, dict] = {}
    avisos = []
    for usuario, equipo, _ip, _mac, nombre, tipo in filas:
        if equipo not in maquinas:
            avisos.append(f"{usuario}: {equipo} no está en macs.csv")
            continue
        d = datos.setdefault(usuario.strip().lower(), {"nombre": " ".join(nombre.split()), "tipo": "A", "equipos": []})
        if tipo == "P":
            d["tipo"] = "P"
        if equipo not in d["equipos"]:
            d["equipos"].append(equipo)
    personas = {u: Persona(u, d["nombre"], d["tipo"], tuple(d["equipos"])) for u, d in datos.items()}
    equipos = {e: Equipo(e, ip, mac, tuple(p for p in personas.values() if e in p.equipos))
               for e, (ip, mac) in maquinas.items()}
    return personas, equipos, avisos


class Directorio:
    usuarios = "reales"
    cuentas: list[dict] = []

    def __init__(self):
        raiz = Path(os.environ.get("CW_DATOS", "/datos"))
        self._ficheros = (raiz / "macs.csv",
                          raiz / "Ubuntu/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py")
        self._aulas = dict(par.split("=") for par in os.environ["CW_AULAS"].split())
        self._reino = os.environ["CW_REINO"]
        self._version: tuple = ()
        self.personas: dict[str, Persona] = {}
        self.equipos: dict[str, Equipo] = {}
        self._escribe_krb5(os.environ["CW_KDC"].split())

    def _escribe_krb5(self, kdcs: list[str]):
        self._krb5 = os.environ.get("CW_KRB5", "/tmp/krb5.conf")
        # Sin «primary_kdc»: con él, kinit repite cada fallo en otro servidor y contaría doble para el bloqueo.
        Path(self._krb5).write_text(
            "[libdefaults]\n"
            f" default_realm = {self._reino}\n"
            " dns_lookup_kdc = false\n dns_lookup_realm = false\n"
            " udp_preference_limit = 1\n"
            f"[realms]\n {self._reino} = {{\n" + "".join(f"  kdc = {k}\n" for k in kdcs) + " }\n", encoding="ascii")

    def recarga(self) -> list[str] | None:
        """Relee los ficheros si han cambiado (p. ej. tras un «git pull»). Devuelve los avisos, o None si siguen igual."""
        version = tuple((s.st_mtime_ns, s.st_size) for s in (f.stat() for f in self._ficheros))
        if version == self._version:
            return None
        macs, usuarios = (f.read_text(encoding="utf-8") for f in self._ficheros)
        personas, equipos, avisos = une(lee_equipos(macs, self._aulas), lee_filas(usuarios))
        if not personas or not equipos:
            raise ValueError("no ha salido ningún usuario o ningún equipo")
        self.personas, self.equipos, self._version = personas, equipos, version
        return avisos

    def autentica(self, usuario: str, clave: str) -> Persona:
        persona = self.personas.get(usuario)
        # Solo se pregunta al AD por quien está en la lista, y con un nombre que no pueda confundirse con una opción.
        if not persona or not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", usuario):
            raise NO_VALE
        if any(c in clave for c in "\0\r\n"):
            raise NO_VALE
        try:
            r = subprocess.run(
                ["kinit", "-c", "MEMORY:web", "-F", "-l", "5m", f"{usuario}@{self._reino}"],
                input=f"{clave}\n".encode(), timeout=20,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,      # lo de «caducada» sale por stdout
                env={"PATH": os.environ.get("PATH", ""), "LC_ALL": "C", "KRB5_CONFIG": self._krb5})
        except subprocess.TimeoutExpired:
            raise Rechazo(503, NO_DISPONIBLE, "kinit no ha terminado en 20 s") from None
        if r.returncode == 0:
            return persona
        error = r.stdout.decode("utf-8", "replace").strip()
        for texto, rechazo in RESPUESTAS:
            if texto in error:
                raise rechazo
        raise Rechazo(503, NO_DISPONIBLE, error.splitlines()[-1][:200] if error else f"kinit: código {r.returncode}")
