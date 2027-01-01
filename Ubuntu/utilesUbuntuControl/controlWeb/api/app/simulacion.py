"""Personas inventadas (Directorio) y equipos simulados (Simulados). NO ENVÍA NADA A LA RED.

Los equipos simulados valen también con usuarios reales. Las IP inventadas son de 192.0.2.0/24 y 198.51.100.0/24, reservadas para documentación: no existen.
"""
import asyncio
import hmac
import random
import time

from .tablero import APAGADO, APAGANDO, ARRANCANDO, ENCENDIDO, FALLO, LISTO, REINICIANDO, SE_PUEDE_ENCENDER, Tablero
from .tipos import Equipo, Persona, Rechazo, Tiempos

CLAVE = "prueba"
NO_ARRANCA = {"SMRD-09", "IABD-12"}
ENCENDIDOS_AL_EMPEZAR = {"SMRD-03", "SMRD-11", "IABD-00", "IABD-04", "IABD-05"}
# Quién hay en los que están encendidos al empezar. En los demás, solo el perfil de un antiguo alumno.
GENTE = {
    "SMRD-03": [("sim09", ["RDP"]), ("sim01", []), ("antiguo3", [])],
    "SMRD-07": [("alumna", ["RDP"]), ("sim17", ["abierta"]), ("antiguo1", [])],
    "SMRD-11": [("sim04", ["SSH"])],
    "IABD-04": [("sim34", ["abierta"])],
    "IABD-05": [("antiguo5", ["local"])],
}
# Lo que impide apagar: un programa (se puede forzar) o una actualización (no).
IMPIDE = {"SMRD-11": ("lo impide VMware (Hay máquinas virtuales abiertas)", True),
          "IABD-05": ("hay una actualización en marcha desde hace 3 minutos", False)}
REDES = {"SMRD": ("192.0.2", 19), "IABD": ("198.51.100", 21)}

ALUMNOS = {
    "SMRD-00": ["Sancho Panza", "Dulcinea del Toboso", "Lázaro de Tormes"],
    "SMRD-01": ["Ana Ozores", "Fermín de Pas"],
    "SMRD-02": ["Fortunata Izquierdo", "Jacinta Arnaiz", "Maximiliano Rubín"],
    "SMRD-03": ["Pablos de Segovia"],
    "SMRD-04": ["Melibea Pleberio", "Calisto de Salamanca"],
    "SMRD-05": ["Segismundo de Polonia", "Rosaura de Moscovia"],
    "SMRD-06": ["Bernarda Alba", "Adela Alba", "Martirio Alba"],
    "SMRD-08": ["Inés de Ulloa"],
    "SMRD-09": ["Juan Tenorio", "Luis Mejía"],
    "SMRD-10": ["Max Estrella", "Latino de Hispalis"],
    "SMRD-11": ["Marianela Téllez"],
    "SMRD-13": ["Andrés Hurtado", "Lulú Minglanilla"],
    "SMRD-14": ["Pepita Jiménez"],
    "SMRD-15": ["Augusto Pérez", "Eugenia Domingo del Arco"],
    "SMRD-16": ["Pascual Duarte"],
    "SMRD-18": ["Benigna de Casia"],
    "IABD-00": ["Aureliano Buendía"], "IABD-01": ["Úrsula Iguarán"], "IABD-02": ["Pedro Páramo"],
    "IABD-03": ["Susana San Juan"], "IABD-04": ["Horacio Oliveira"], "IABD-05": ["Lucía la Maga"],
    "IABD-06": ["Santiago Nasar"], "IABD-07": ["Ángela Vicario"], "IABD-08": ["Artemio Cruz"],
    "IABD-09": ["Clara del Valle"], "IABD-10": ["Esteban Trueba"], "IABD-11": ["Tita de la Garza"],
    "IABD-12": ["Florentino Ariza"],
}


def _personas() -> list[Persona]:
    lista = [
        Persona("alumna", "Carmen Laforet de Prueba", "A", ("SMRD-07",)),
        Persona("alumno", "Juan Tenorio de Prueba", "A", ("SMRD-09",)),
        Persona("profesora", "María Moliner de Prueba", "P", ("SMRD-18", "IABD-16")),
        Persona("profesor", "Antonio Nebrija de Prueba", "P", ("IABD-19",)),
    ]
    n = 0
    for equipo, nombres in ALUMNOS.items():
        for nombre in nombres:
            n += 1
            lista.append(Persona(f"sim{n:02d}", nombre, "A", (equipo,)))
    return lista


class Directorio:
    usuarios = "simulados"
    cuentas = [
        {"usuario": "alumna", "clave": CLAVE, "texto": "Alumna"},
        {"usuario": "alumno", "clave": CLAVE, "texto": "Alumno con el equipo averiado"},
        {"usuario": "profesora", "clave": CLAVE, "texto": "Profesora con dos aulas"},
    ]

    def __init__(self):
        self.personas = {p.usuario: p for p in _personas()}
        self.equipos: dict[str, Equipo] = {}
        for aula, (red, cuantos) in REDES.items():
            for i in range(cuantos):
                eq = f"{aula}-{i:02d}"
                usuarios = tuple(p for p in self.personas.values() if eq in p.equipos)
                self.equipos[eq] = Equipo(eq, f"{red}.{120 + i}", usuarios=usuarios)

    def recarga(self) -> None:
        """Nunca cambia."""

    def autentica(self, usuario: str, clave: str) -> Persona:
        if usuario not in self.personas or not hmac.compare_digest(clave.encode(), CLAVE.encode()):
            raise Rechazo(401, "El usuario o la contraseña no son correctos.", "contraseña", cuenta=True)
        return self.personas[usuario]


GIB = 2**30


def ficha(equipo: str, gente: list, completa: bool) -> dict:
    """Una ficha inventada, con la forma de las de equipo.py. IABD lleva ZFS y NVIDIA; SMRD-11, lo justo y con problemas."""
    iabd, apurado, ahora = equipo.startswith("IABD"), equipo == "SMRD-11", time.time()
    uso, total = random.randint(4, 35), 64 * GIB if iabd else 16 * GIB
    arc = 21 * GIB if iabd else 0
    programas = round(total * (0.91 if apurado else 0.18)) + random.randint(0, GIB // 4)
    cache, libre = total // 20, 0
    libre = max(0, total - programas - cache - arc)
    graficas = [{"nombre": "NVIDIA GeForce RTX 4060 Ti", "vram": 16 * GIB, "vram_usada": round(random.uniform(1, 3) * GIB),
                 "uso": random.randint(0, 40), "temp": random.randint(38, 55), "controlador": "nvidia 595.112.13"}] if iabd else []
    graficas.append({"nombre": "AMD Granite Ridge" if iabd else "Intel UHD Graphics 630", "vram": GIB // 2 if iabd else None,
                     "vram_usada": GIB // 16 if iabd else None, "uso": 2 if iabd else None, "temp": None,
                     "controlador": "amdgpu" if iabd else None if apurado else "i915"})
    r = {"sesiones": [{"usuario": u, "como": c, "ip": "198.51.100.77" if c in ("RDP", "SSH") else "",
                       "desde": round(ahora - 4000)} for u, como in gente for c in como],
         "perfiles": [u for u, _ in gente], "graficas": graficas,
         "ram": {"total": total, "libre": libre, "cache": cache, "programas": programas,
                 "disponible": libre + cache + max(0, arc - 2 * GIB), "swap": 16 * GIB, "swap_usada": 3 * GIB if apurado else 0,
                 "arc": {"usado": arc, "maximo": 62 * GIB, "aciertos": 97} if iabd else None},
         "cpu": {"uso": uso, "hilos": 32 if iabd else 8, "temp": random.randint(40, 62) if iabd else None}}
    if not completa:
        return r
    raiz = 100 * GIB if iabd else 440 * GIB
    discos = [{"punto": "/", "tipo": "ext4", "origen": "/dev/nvme0n1p3", "total": raiz,
               "usado": round(raiz * (0.95 if apurado else 0.41)), "libre": round(raiz * (0.01 if apurado else 0.54)), "pool": None}]
    pools = []
    if iabd:
        discos += [{"punto": "/datos", "tipo": "zfs", "origen": "tank/datos", "total": 920 * GIB, "usado": 310 * GIB,
                    "libre": 610 * GIB, "pool": "tank"},
                   {"punto": "/home", "tipo": "zfs", "origen": "rpool/home", "total": 340 * GIB, "usado": 96 * GIB,
                    "libre": 244 * GIB, "pool": "rpool"}]
        pools = [{"nombre": n, "salud": "ONLINE", "dedup": d, "compresion": c, "revisando": False,
                  "revision": round(ahora - 19 * 86400), "errores": 0} for n, d, c in (("rpool", 1.37, 1.62), ("tank", 1.0, 1.18))]
    avisos = []
    if equipo in IMPIDE:
        t = IMPIDE[equipo][0]
        avisos.append({"grave": False, "texto": f"{t[0].upper()}{t[1:]}."})
    if apurado:
        avisos = [{"grave": True, "texto": t} for t in ("/ está casi lleno.", "Queda poca memoria.",
                                                        "Intel UHD Graphics 630: falta su controlador.")] + avisos
    return r | {
        "discos": discos, "pools": pools, "avisos": avisos,
        "instalado": {"vmware": "" if apurado else "26.0.1" if iabd else "17.6.4", "virtualbox": "7.2.4" if equipo[-1] in "05" else "",
                      "vscode": "1.107.1", "flatpak": "1.16.1", "flatpak_apps": 9 if iabd else 1},
        "programas": [{"nombre": n, "usuario": u, "memoria": round(m * GIB), "cpu": c} for n, u, m, c in (
            *((n, gente[0][0], m, c) for n, m, c in (("vmware-vmx", 6.2, 9), ("firefox", 2.1, 4), ("gnome-shell", 0.6, 1)) if gente),
            ("mysqld", None, 0.4, 0), ("snapd", None, 0.05, 0))],
        "sistema": {"so": "Ubuntu 26.04.1 LTS", "nucleo": "7.0.0-56-generic", "encendido": round(ahora - 3 * 3600),
                    "cpu": "AMD Ryzen 9 9950X" if iabd else "Intel Core i7-8700"}}


class Simulados:
    tiempos = Tiempos(arranque=18, limite=30)

    def __init__(self, tablero: Tablero):
        self.tablero = tablero
        self.equipos: list[str] = []
        self._tareas: dict[str, asyncio.Task] = {}
        self._gente = dict(GENTE)

    def enciende(self, equipo: str) -> bool:
        if self.tablero.estado(equipo) not in SE_PUEDE_ENCENDER:
            return False
        self.tablero.pon(equipo, ARRANCANDO)
        self._tareas[equipo] = asyncio.create_task(self._arranca(equipo))
        return True

    async def consulta(self, equipo: str) -> dict:
        await asyncio.sleep(random.uniform(0.1, 0.6))
        return {"gente": [{"usuario": u, "como": c} for u, c in self._gente.get(equipo, [("antiguo1", [])])]}

    async def ficha(self, equipo: str, completa: bool) -> dict:
        await asyncio.sleep(random.uniform(0.3, 0.9))
        return {"ficha": ficha(equipo, self._gente.get(equipo, [("antiguo1", [])]), completa)}

    async def carpetas(self, equipo: str, usuario: str) -> dict:
        await asyncio.sleep(1.5)
        if usuario not in [u for u, _ in self._gente.get(equipo, [("antiguo1", [])])]:
            return {"carpetas": None, "motivo": "no_tiene"}

        def c(nombre: str, mb: int, *hijas: dict, otras: int = 0) -> dict:
            suma = sum(h["tam"] for h in hijas)
            return {"nombre": nombre, "tam": mb * 2**20, "hijas": list(hijas), "otras": otras, "tam_otras": otras * 2**18,
                    "sueltos": max(0, mb * 2**20 - suma - otras * 2**18)}
        dias = {"sim01": 47, "antiguo3": 412}.get(usuario, 0)
        return {"motivo": "", "reciente": round(time.time() - dias * 86400 - 60), "carpetas": c(
            usuario, 39_500, c("vmware", 27_300, c("Windows 11 x64", 21_000), c("Debian 13", 6_200)),
            c("Descargas", 6_100, c("isos", 5_200)), c(".cache", 2_900, c("mozilla", 1_700), c("pip", 900)),
            c("Documentos", 1_200, c("Proyecto de fin de curso con un nombre bastante largo", 800), otras=7),
            c("snap", 740), c(".config", 310), c("Imágenes", 48), otras=9)}

    async def borra(self, equipo: str, usuario: str) -> dict:
        await asyncio.sleep(1.5)
        hay = self._gente.get(equipo, [("antiguo1", [])])
        suyo = [como for u, como in hay if u == usuario]
        if not suyo:
            return {"resultado": "negado", "detalle": "no tiene carpeta en /home", "forzable": False}
        if suyo[0]:
            return {"resultado": "ocupado", "gente": [{"usuario": usuario, "como": suyo[0]}]}
        self._gente[equipo] = [(u, c) for u, c in hay if u != usuario]
        return {"resultado": "hecho", "acabado": True}

    async def apaga(self, equipo: str, avisados: list[str], reiniciar: bool, forzar: bool) -> dict:
        r = await self.consulta(equipo)
        if any(g["como"] and g["usuario"] not in avisados for g in r["gente"]):
            return r | {"resultado": "ocupado"}
        if equipo in IMPIDE and not (forzar and IMPIDE[equipo][1]):
            return r | {"resultado": "negado", "detalle": IMPIDE[equipo][0], "forzable": IMPIDE[equipo][1]}
        self.tablero.pon(equipo, REINICIANDO if reiniciar else APAGANDO)
        self._tareas[equipo] = asyncio.create_task(self._para(equipo, reiniciar))
        return r | {"resultado": "hecho"}

    async def _para(self, equipo: str, reiniciar: bool):
        await asyncio.sleep(random.uniform(4, 8))
        self._gente[equipo] = [(u, []) for u, _ in self._gente.get(equipo, [("antiguo1", [])])]
        if not reiniciar:
            self.tablero.pon(equipo, APAGADO)
            return
        self.tablero.pon(equipo, ENCENDIDO)
        await asyncio.sleep(4)
        self.tablero.pon(equipo, LISTO)

    async def _arranca(self, equipo: str):
        if equipo in NO_ARRANCA:
            await asyncio.sleep(self.tiempos.limite)
            self.tablero.pon(equipo, FALLO)
            return
        await asyncio.sleep(random.uniform(9, 20))
        self.tablero.pon(equipo, ENCENDIDO)
        await asyncio.sleep(random.uniform(4, 8))
        self.tablero.pon(equipo, LISTO)

    def reinicia(self):
        """Deja los equipos simulados como al empezar."""
        for t in self._tareas.values():
            t.cancel()
        self._tareas.clear()
        self._gente = dict(GENTE)
        for e in self.equipos:
            self.tablero.fallidos.pop(e, None)
            self.tablero.pon(e, LISTO if e in ENCENDIDOS_AL_EMPEZAR else APAGADO)
