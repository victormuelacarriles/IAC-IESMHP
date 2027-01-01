"""Sesiones y límite de intentos, en memoria: se pierden al reiniciar el contenedor.

La entrada se atiende en varios hilos a la vez: de ahí los cerrojos.
"""
import secrets
import time
from collections import deque
from threading import Lock

GALLETA = "__Host-controlweb"
DURACION = 4 * 3600                # s desde que se entra
VENTANA = 15 * 60                  # s en los que cuentan los fallos
FALLOS_USUARIO = 4
FALLOS_IP = 150                    # alto: muchos llegan con la IP del router (10.0.32.254)


class Sesiones:
    def __init__(self):
        self._vivas: dict[str, tuple[str, float]] = {}
        self._cerrojo = Lock()

    def abre(self, usuario: str) -> str:
        ahora = time.monotonic()
        clave = secrets.token_urlsafe(32)
        with self._cerrojo:
            self._vivas = {k: v for k, v in self._vivas.items() if v[1] > ahora}
            self._vivas[clave] = (usuario, ahora + DURACION)
        return clave

    def busca(self, clave: str | None) -> str | None:
        usuario, caduca = self._vivas.get(clave or "", (None, 0.0))
        return usuario if caduca > time.monotonic() else None

    def cierra(self, clave: str | None):
        with self._cerrojo:
            self._vivas.pop(clave or "", None)


class Intentos:
    """Cuenta los fallos por usuario y por IP, para no bloquear cuentas del dominio desde la web.

    El intento se apunta ANTES de comprobar la contraseña y se borra si acierta: así, muchas peticiones
    a la vez no se cuelan por encima del límite.
    """

    def __init__(self):
        self._fallos: dict[tuple[str, str], deque[float]] = {}
        self._cerrojo = Lock()

    def _recientes(self, k) -> deque[float]:
        d = self._fallos.get(k, deque())
        while d and d[0] < time.monotonic() - VENTANA:
            d.popleft()
        return d

    def apunta(self, usuario: str, ip: str) -> int:
        """0 = adelante, y queda apuntado. Si no, segundos que faltan para poder probar otra vez."""
        with self._cerrojo:
            falta = 0.0
            for k, tope in ((("u", usuario), FALLOS_USUARIO), (("ip", ip), FALLOS_IP)):
                d = self._recientes(k)
                if len(d) >= tope:
                    falta = max(falta, d[-tope] + VENTANA - time.monotonic())
            if falta > 0:
                return int(falta) + 1
            if len(self._fallos) > 5000:
                self._fallos = {k: d for k in list(self._fallos) if (d := self._recientes(k))}
            for k in (("u", usuario), ("ip", ip)):
                self._fallos.setdefault(k, deque()).append(time.monotonic())
            return 0

    def borra(self, usuario: str, ip: str, todos: bool):
        """Quita el intento apuntado; con «todos», también los anteriores de ese usuario (ha acertado)."""
        with self._cerrojo:
            for k in (("u", usuario), ("ip", ip)):
                if d := self._fallos.get(k):
                    d.pop()
            if todos:
                self._fallos.pop(("u", usuario), None)
