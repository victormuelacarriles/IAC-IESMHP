"""Sesiones y límite de intentos, en memoria: se pierden al reiniciar el contenedor."""
import secrets
import time
from collections import deque

from .tipos import Persona

GALLETA = "__Host-controlweb"
DURACION = 4 * 3600                # s desde que se entra
VENTANA = 15 * 60                  # s en los que cuentan los fallos
FALLOS_USUARIO = 5
FALLOS_IP = 30


class Sesiones:
    def __init__(self):
        self._vivas: dict[str, tuple[Persona, float]] = {}

    def abre(self, persona: Persona) -> str:
        ahora = time.monotonic()
        self._vivas = {k: v for k, v in self._vivas.items() if v[1] > ahora}
        clave = secrets.token_urlsafe(32)
        self._vivas[clave] = (persona, ahora + DURACION)
        return clave

    def busca(self, clave: str | None) -> Persona | None:
        persona, caduca = self._vivas.get(clave or "", (None, 0.0))
        return persona if caduca > time.monotonic() else None

    def cierra(self, clave: str | None):
        self._vivas.pop(clave or "", None)


class Intentos:
    """Cuenta los fallos por usuario y por IP, para no bloquear cuentas del dominio desde la web."""

    def __init__(self):
        self._fallos: dict[tuple[str, str], deque[float]] = {}

    def _recientes(self, k) -> deque[float]:
        d = self._fallos.get(k, deque())
        while d and d[0] < time.monotonic() - VENTANA:
            d.popleft()
        return d

    def espera(self, usuario: str, ip: str) -> int:
        """Segundos que faltan para poder probar otra vez (0 = ya se puede)."""
        falta = 0.0
        for k, tope in ((("u", usuario), FALLOS_USUARIO), (("ip", ip), FALLOS_IP)):
            d = self._recientes(k)
            if len(d) >= tope:
                falta = max(falta, d[-tope] + VENTANA - time.monotonic())
        return int(falta) + 1 if falta > 0 else 0

    def falla(self, usuario: str, ip: str):
        if len(self._fallos) > 5000:
            self._fallos = {k: d for k in list(self._fallos) if (d := self._recientes(k))}
        for k in (("u", usuario), ("ip", ip)):
            self._fallos.setdefault(k, deque()).append(time.monotonic())

    def acierta(self, usuario: str):
        self._fallos.pop(("u", usuario), None)
