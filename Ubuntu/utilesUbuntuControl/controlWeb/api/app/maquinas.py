"""Equipos reales y simulados sobre un mismo tablero.

CW_EQUIPOS_REALES dice cuáles son de verdad; a los demás no se les envía nada.
"""
import asyncio
import logging
import time

from . import red
from .simulacion import Simulados
from .tablero import APAGADO, ARRANCANDO, ENCENDIDO, FALLO, LISTO, SE_PUEDE_ENCENDER, Tablero
from .tipos import Equipo, Tiempos

registro = logging.getLogger("controlweb")
RONDA = 5                          # s entre comprobaciones
FALTAS = 3                         # pings seguidos sin respuesta para darlo por apagado
REPITE_WOL = 60                    # s sin respuesta para repetir la señal, una vez
RDP_INSISTE = 180                  # s mirando el escritorio remoto en cada ronda; después, cada RDP_LUEGO
RDP_LUEGO = 60


class Reales:
    tiempos = Tiempos(arranque=40, limite=300)   # IABD-05 tardó 35 s (2027-01-01)

    def __init__(self, tablero: Tablero):
        self.tablero = tablero
        self.equipos: dict[str, Equipo] = {}
        self._faltas: dict[str, int] = {}
        self._repetido: set[str] = set()
        self._rdp: dict[str, float] = {}       # última vez que se miró el 3389

    def enciende(self, equipo: str) -> bool:
        if self.tablero.estado(equipo) not in SE_PUEDE_ENCENDER:
            return False
        e = self.equipos[equipo]
        red.envia_wol(e.mac, e.ip)
        self._repetido.discard(equipo)
        self._cambia(equipo, ARRANCANDO)
        return True

    def _cambia(self, equipo: str, estado: str):
        antes, segundos = self.tablero.estado(equipo), self.tablero.segundos(equipo)
        if antes != estado:
            registro.info("EQUIPO %s: %s -> %s (tras %d s)", equipo, antes, estado, segundos)
            self.tablero.pon(equipo, estado)

    async def ronda(self):
        """Mira todos los equipos reales una vez."""
        vivos = await red.ping([e.ip for e in self.equipos.values()])
        por_mirar = []
        for eq, e in self.equipos.items():
            estado = self.tablero.estado(eq)
            if e.ip in vivos:
                self._faltas[eq] = 0
                if estado in (APAGADO, ARRANCANDO, FALLO):
                    self._cambia(eq, ENCENDIDO)
                    self._rdp.pop(eq, None)
                # Con el escritorio ya listo no se vuelve a mirar: cada conexión al 3389 deja rastro en el
                # equipo, y el Monitor lee esos registros.
                if self.tablero.estado(eq) == ENCENDIDO:
                    cada = 0 if self.tablero.segundos(eq) < RDP_INSISTE else RDP_LUEGO
                    if time.monotonic() - self._rdp.get(eq, float("-inf")) >= cada:
                        self._rdp[eq] = time.monotonic()
                        por_mirar.append(eq)
            elif estado == ARRANCANDO:
                segundos = self.tablero.segundos(eq)
                if segundos >= self.tiempos.limite:
                    self._cambia(eq, FALLO)
                elif segundos >= REPITE_WOL and eq not in self._repetido:
                    self._repetido.add(eq)
                    registro.info("EQUIPO %s: no responde, se repite la señal", eq)
                    red.envia_wol(e.mac, e.ip)
            elif estado in (ENCENDIDO, LISTO):
                self._faltas[eq] = self._faltas.get(eq, 0) + 1
                if self._faltas[eq] >= FALTAS:
                    self._cambia(eq, APAGADO)
        abiertos = await asyncio.gather(*(red.rdp_abierto(self.equipos[eq].ip) for eq in por_mirar))
        for eq, abierto in zip(por_mirar, abiertos):
            if abierto and eq in self.equipos and self.tablero.estado(eq) == ENCENDIDO:
                self._cambia(eq, LISTO)


class Maquinas:
    def __init__(self, equipos: dict[str, Equipo], reales: str):
        self._pedidos = set(reales.upper().split())
        self.tablero = Tablero(equipos)
        self._reales = Reales(self.tablero)
        self._simulados = Simulados(self.tablero)
        self._reparte(equipos)
        if sobran := self._pedidos - set(equipos) - {"TODOS"}:
            raise ValueError(f"CW_EQUIPOS_REALES: no existen {', '.join(sorted(sobran))}")
        self._simulados.reinicia()

    def _reparte(self, equipos: dict[str, Equipo]):
        todos = "TODOS" in self._pedidos
        self._reales.equipos = {k: e for k, e in equipos.items() if todos or k in self._pedidos}
        self._simulados.equipos = [k for k in equipos if k not in self._reales.equipos]

    def ajusta(self, equipos: dict[str, Equipo]):
        """Aplica un cambio en macs.csv."""
        self.tablero.ajusta(equipos)
        self._reparte(equipos)

    @property
    def reales(self) -> list[str]:
        return list(self._reales.equipos)

    @property
    def hay_simulados(self) -> bool:
        return bool(self._simulados.equipos)

    def es_real(self, equipo: str) -> bool:
        return equipo in self._reales.equipos

    def tiempos(self, equipo: str) -> Tiempos:
        return (self._reales if self.es_real(equipo) else self._simulados).tiempos

    def enciende(self, equipo: str) -> bool:
        return (self._reales if self.es_real(equipo) else self._simulados).enciende(equipo)

    def reinicia_simulados(self):
        self._simulados.reinicia()

    async def ronda(self):
        await self._reales.ronda()

    async def vigila(self):
        ultimo = ""
        while True:
            await asyncio.sleep(RONDA)
            try:
                await self.ronda()
                ultimo = ""
            except Exception as e:
                if repr(e) != ultimo:
                    registro.exception("EQUIPOS fallo al comprobarlos; se sigue intentando")
                ultimo = repr(e)
