"""Equipos reales y simulados sobre un mismo tablero.

CW_EQUIPOS_REALES dice cuáles son de verdad; a los demás no se les envía nada.
"""
import asyncio
import json
import logging
import os
import time
from pathlib import Path

from . import gente, red
from .simulacion import Simulados
from .tablero import (APAGADO, APAGANDO, ARRANCANDO, ENCENDIDO, FALLO, LISTO, REINICIANDO, SE_PUEDE_APAGAR,
                      SE_PUEDE_ENCENDER, Tablero)
from .tipos import Equipo, Tiempos

registro = logging.getLogger("controlweb")
RONDA = 5                          # s entre comprobaciones
FALTAS = 3                         # pings seguidos sin respuesta para darlo por apagado
LIMITE_APAGADO = 300               # s respondiendo tras la orden para darla por fallida. IABD-06 tardó 174 s
FALTAS_REINICIO = 2                # pings seguidos sin respuesta para saber que se está reiniciando
LIMITE_REINICIO = 600              # s desde la orden de reiniciar hasta darlo por fallido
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
        self._caidos: set[str] = set()         # de los que se reinician, los que ya han dejado de responder
        self._rdp: dict[str, float] = {}       # última vez que se miró el 3389

    def enciende(self, equipo: str) -> bool:
        if self.tablero.estado(equipo) not in SE_PUEDE_ENCENDER:
            return False
        e = self.equipos[equipo]
        red.envia_wol(e.mac, e.ip)
        self._repetido.discard(equipo)
        self._cambia(equipo, ARRANCANDO)
        return True

    async def consulta(self, equipo: str) -> dict:
        return await gente.pide("consulta", equipo)

    async def ficha(self, equipo: str, completa: bool) -> dict:
        return await gente.pide("ficha", equipo, completa=completa)

    async def carpetas(self, equipo: str, usuario: str) -> dict:
        return await gente.pide("carpetas", equipo, usuario=usuario)

    async def borra(self, equipo: str, usuario: str) -> dict:
        return await gente.pide("borra", equipo, usuario=usuario)

    async def apaga(self, equipo: str, avisados: list[str], reiniciar: bool, forzar: bool) -> dict:
        r = await gente.pide("reinicia" if reiniciar else "apaga", equipo, avisados=avisados, forzar=forzar)
        if r.get("resultado") == "hecho" and equipo in self.equipos:
            self._faltas[equipo] = 0
            self._caidos.discard(equipo)
            self._cambia(equipo, REINICIANDO if reiniciar else APAGANDO)
        return r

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
                if estado in (APAGADO, ARRANCANDO, FALLO) or (estado == REINICIANDO and eq in self._caidos):
                    self._cambia(eq, ENCENDIDO)
                    self._rdp.pop(eq, None)
                elif estado in (APAGANDO, REINICIANDO) and self.tablero.segundos(eq) >= LIMITE_APAGADO:
                    registro.warning("EQUIPO %s: sigue encendido tras la orden de %s", eq,
                                     "apagar" if estado == APAGANDO else "reiniciar")
                    self._cambia(eq, ENCENDIDO)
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
            elif estado == REINICIANDO:
                self._faltas[eq] = self._faltas.get(eq, 0) + 1
                if self._faltas[eq] >= FALTAS_REINICIO:
                    self._caidos.add(eq)
                if self.tablero.segundos(eq) >= LIMITE_REINICIO:
                    self._cambia(eq, FALLO)
            elif estado in (ENCENDIDO, LISTO, APAGANDO):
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
        self._cuentas: dict[tuple, asyncio.Task] = {}
        carpeta = os.environ.get("CW_ESTADO")
        self._fichero = Path(carpeta, "fallidos.json") if carpeta else None
        self._guardados: dict = {}
        self._recupera()

    def _recupera(self):
        """Los encendidos fallidos se guardan para no perderlos al reiniciar la web."""
        if not self._fichero or not self._fichero.exists():
            return
        try:
            datos = json.loads(self._fichero.read_text(encoding="utf-8"))
            self.tablero.recuerda({e: f for e, f in datos.items() if self.es_real(e)})
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            registro.warning("EQUIPOS no se leen los encendidos fallidos: %s", e)
        self._guardados = self._fallidos()

    def _fallidos(self) -> dict:
        return {e: f for e, f in self.tablero.fallidos.items() if self.es_real(e)}

    def _guarda(self):
        ahora = self._fallidos()
        if not self._fichero or ahora == self._guardados:
            return
        self._guardados = ahora
        try:
            nuevo = self._fichero.with_suffix(".nuevo")
            nuevo.write_text(json.dumps(ahora), encoding="utf-8")
            nuevo.replace(self._fichero)
        except OSError as e:
            registro.warning("EQUIPOS no se guardan los encendidos fallidos: %s", e)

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

    async def consulta(self, equipo: str) -> dict:
        """Quién hay en un equipo encendido (ver agente.py)."""
        return await (self._reales if self.es_real(equipo) else self._simulados).consulta(equipo)

    async def ficha(self, equipo: str, completa: bool) -> dict:
        return await self._una_vez((equipo, completa), lambda q: q.ficha(equipo, completa))

    async def carpetas(self, equipo: str, usuario: str) -> dict:
        """Lo que ocupa cada carpeta de un usuario. Puede tardar."""
        return await self._una_vez((equipo, usuario), lambda q: q.carpetas(equipo, usuario))

    async def borra(self, equipo: str, usuario: str) -> dict:
        """Borra para siempre el perfil de un usuario. Quién puede pedirlo, en encendido.py."""
        return await self._una_vez((equipo, usuario, "borra"), lambda q: q.borra(equipo, usuario))

    async def _una_vez(self, clave: tuple, pregunta) -> dict:
        """Si ya se está preguntando lo mismo, espera a esa respuesta: nadie puede acaparar al agente insistiendo."""
        if clave not in self._cuentas:
            quien = self._reales if self.es_real(clave[0]) else self._simulados
            self._cuentas[clave] = t = asyncio.create_task(pregunta(quien))
            t.add_done_callback(lambda _: self._cuentas.pop(clave, None))
        return await asyncio.shield(self._cuentas[clave])

    async def apaga(self, equipo: str, avisados: list[str], reiniciar: bool = False, forzar: bool = False) -> dict:
        """Lo apaga o reinicia si todos los que tienen sesión están entre los avisados."""
        if self.tablero.estado(equipo) not in SE_PUEDE_APAGAR:
            return {"gente": [], "resultado": "ya"}
        return await (self._reales if self.es_real(equipo) else self._simulados).apaga(equipo, avisados, reiniciar, forzar)

    def reinicia_simulados(self):
        self._simulados.reinicia()

    async def ronda(self):
        await self._reales.ronda()
        self._guarda()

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
