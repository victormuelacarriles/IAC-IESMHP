"""Estado de los equipos y reparto de los cambios a los navegadores.

Se comprueba cada equipo una vez para todos; cada navegador abierto es una Suscripcion.
"""
import asyncio
import time

APAGADO, ARRANCANDO, ENCENDIDO, LISTO, FALLO = "apagado", "arrancando", "encendido", "listo", "fallo"
SE_PUEDE_ENCENDER = {APAGADO, FALLO}


class Suscripcion:
    """Guarda qué equipos han cambiado, no cada cambio: un navegador lento no acumula memoria."""

    def __init__(self):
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
        self._suscripciones: set[Suscripcion] = set()

    def ajusta(self, equipos):
        """Añade los equipos nuevos y quita los que ya no están."""
        ahora = time.time()
        self._estados = {e: self._estados.get(e, (APAGADO, ahora)) for e in equipos}

    def estado(self, equipo: str) -> str:
        return self._estados[equipo][0]

    def segundos(self, equipo: str) -> float:
        """Tiempo que lleva en su estado."""
        return time.time() - self._estados[equipo][1]

    def pon(self, equipo: str, estado: str):
        if equipo in self._estados and self._estados[equipo][0] != estado:
            self._estados[equipo] = (estado, time.time())
            for s in self._suscripciones:
                s.anota(equipo)

    def foto(self, equipos) -> dict:
        """Lo que se manda al navegador. «ahora» corrige el desfase de su reloj."""
        return {
            "ahora": round(time.time() * 1000),
            "equipos": {e: {"estado": self._estados[e][0], "desde": round(self._estados[e][1] * 1000)}
                        for e in equipos if e in self._estados},
        }

    def suscribe(self) -> Suscripcion:
        s = Suscripcion()
        self._suscripciones.add(s)
        return s

    def olvida(self, s: Suscripcion):
        self._suscripciones.discard(s)
