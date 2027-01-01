"""Personas inventadas (Directorio) y equipos simulados (Equipos). NO ENVÍA NADA A LA RED.

Los equipos simulados valen también con usuarios reales. Las IP inventadas son de 192.0.2.0/24 y 198.51.100.0/24, reservadas para documentación: no existen.
"""
import asyncio
import hmac
import random

from .tablero import APAGADO, ARRANCANDO, ENCENDIDO, FALLO, LISTO, SE_PUEDE_ENCENDER, Tablero
from .tipos import Equipo, Persona, Rechazo, Tiempos

CLAVE = "prueba"
NO_ARRANCA = {"SMRD-09", "IABD-12"}
ENCENDIDOS_AL_EMPEZAR = {"SMRD-03", "SMRD-11", "IABD-00", "IABD-04", "IABD-05"}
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
                self.equipos[eq] = Equipo(eq, f"{red}.{120 + i}", usuarios)

    def recarga(self) -> None:
        """Nunca cambia."""

    def autentica(self, usuario: str, clave: str) -> Persona:
        if usuario not in self.personas or not hmac.compare_digest(clave.encode(), CLAVE.encode()):
            raise Rechazo(401, "El usuario o la contraseña no son correctos.", "contraseña", cuenta=True)
        return self.personas[usuario]


class Equipos:
    nombre = "simulados"
    tiempos = Tiempos(arranque=18, limite=30)

    def __init__(self, equipos):
        self.tablero = Tablero(equipos)
        self._tareas: dict[str, asyncio.Task] = {}
        self._equipos = equipos
        self.reinicia()

    def ajusta(self, equipos):
        self._equipos = equipos
        self.tablero.ajusta(equipos)

    def enciende(self, equipo: str) -> bool:
        if self.tablero.estado(equipo) not in SE_PUEDE_ENCENDER:
            return False
        self.tablero.pon(equipo, ARRANCANDO)
        self._tareas[equipo] = asyncio.create_task(self._arranca(equipo))
        return True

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
        """Deja el centro como al empezar."""
        for t in self._tareas.values():
            t.cancel()
        self._tareas.clear()
        for e in self._equipos:
            self.tablero.pon(e, LISTO if e in ENCENDIDOS_AL_EMPEZAR else APAGADO)
