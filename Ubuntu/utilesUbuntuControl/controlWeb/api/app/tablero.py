"""Estado de los equipos y reparto de los cambios a los navegadores.

Se comprueba cada equipo una vez para todos; cada navegador abierto es una Suscripcion.
"""
import asyncio
import time

APAGADO, ARRANCANDO, ENCENDIDO, LISTO, FALLO = "apagado", "arrancando", "encendido", "listo", "fallo"
APAGANDO, REINICIANDO = "apagando", "reiniciando"
SE_PUEDE_ENCENDER = {APAGADO, FALLO}
SE_PUEDE_APAGAR = {ENCENDIDO, LISTO}


class Suscripcion:
    """Guarda qué equipos han cambiado, no cada cambio: un navegador lento no acumula memoria."""

    def __init__(self, con_gente: set[str]):
        self.con_gente = con_gente         # equipos de los que puede saber quién hay (solo profesores)
        self.pendientes: set[str] = set()
        self.aviso = asyncio.Event()

    def anota(self, equipo: str):
        self.pendientes.add(equipo)
        self.aviso.set()

    async def espera(self, segundos: float) -> set[str]:
        try:
            await asyncio.wait_for(self.aviso.wait(), segundos)
        except TimeoutError:
            return set()
        self.aviso.clear()
        cambiados, self.pendientes = self.pendientes, set()
        return cambiados


class Tablero:
    def __init__(self, equipos):
        ahora = time.time()
        self._estados = {e: (APAGADO, ahora) for e in equipos}
        self._gente: dict[str, dict] = {}
        # Encendidos fallidos seguidos desde la última vez que respondió: {"cuando": ms del último intento, "veces": n}
        self.fallidos: dict[str, dict] = {}
        self._suscripciones: set[Suscripcion] = set()

    def ajusta(self, equipos):
        """Añade los equipos nuevos y quita los que ya no están."""
        ahora = time.time()
        self._estados = {e: self._estados.get(e, (APAGADO, ahora)) for e in equipos}
        self._gente = {e: g for e, g in self._gente.items() if e in self._estados}
        self.fallidos = {e: f for e, f in self.fallidos.items() if e in self._estados}

    def equipos(self) -> list[str]:
        return list(self._estados)

    def existe(self, equipo: str) -> bool:
        return equipo in self._estados

    def estado(self, equipo: str) -> str:
        return self._estados[equipo][0]

    def segundos(self, equipo: str) -> float:
        """Tiempo que lleva en su estado."""
        return time.time() - self._estados[equipo][1]

    def pon(self, equipo: str, estado: str):
        if equipo in self._estados and self._estados[equipo][0] != estado:
            if estado == FALLO:
                self.fallidos[equipo] = {"cuando": round(self._estados[equipo][1] * 1000),
                                         "veces": self.fallidos.get(equipo, {}).get("veces", 0) + 1}
            elif estado in (ENCENDIDO, LISTO):
                self.fallidos.pop(equipo, None)
            self._estados[equipo] = (estado, time.time())
            for s in self._suscripciones:
                s.anota(equipo)

    def recuerda(self, fallidos: dict[str, dict]):
        """Los fallos de antes de reiniciar la web."""
        for e, f in fallidos.items():
            if e in self._estados:
                self.fallidos[e] = {"cuando": int(f["cuando"]), "veces": int(f["veces"])}
                self._estados[e] = (FALLO, f["cuando"] / 1000)

    def gente(self, equipo: str) -> dict | None:
        return self._gente.get(equipo)

    def pon_gente(self, equipo: str, datos: dict | None):
        """Quién hay: {"gente": [...]}, {"aviso": motivo de que no se sepa} o None."""
        if self._gente.get(equipo) == datos:
            return
        if datos is None:
            del self._gente[equipo]
        else:
            self._gente[equipo] = datos
        for s in self._suscripciones:
            if equipo in s.con_gente:
                s.anota(equipo)

    def mirados(self) -> set[str]:
        """Equipos que algún profesor tiene ahora en pantalla."""
        return set().union(*(s.con_gente for s in self._suscripciones))

    def foto(self, equipos, con_gente=frozenset()) -> dict:
        """Lo que se manda al navegador. «ahora» corrige el desfase de su reloj."""
        return {
            "ahora": round(time.time() * 1000),
            "equipos": {e: {"estado": self._estados[e][0], "desde": round(self._estados[e][1] * 1000)}
                        | ({"fallido": self.fallidos[e]} if e in self.fallidos else {})
                        | (self._gente.get(e, {}) if e in con_gente else {})
                        for e in equipos if e in self._estados},
        }

    def suscribe(self, con_gente: set[str]) -> Suscripcion:
        s = Suscripcion(con_gente)
        self._suscripciones.add(s)
        return s

    def olvida(self, s: Suscripcion):
        self._suscripciones.discard(s)
