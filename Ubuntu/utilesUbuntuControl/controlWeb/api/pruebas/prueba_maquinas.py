"""Encendido real con la red sustituida por una falsa: no envía nada.
Uso, desde api/:  python -m unittest pruebas/prueba_maquinas.py"""
import unittest
from types import SimpleNamespace
from unittest import mock

from app import maquinas as m
from app import red
from app.tipos import Equipo

EQUIPOS = {e: Equipo(e, f"192.0.2.{i}", f"02:00:00:00:00:{i:02x}") for i, e in enumerate(("A-01", "A-02", "A-03"), 1)}


class Maquinas(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.vivos, self.rdp, self.wol, self.preguntados, self.mirados = set(), set(), [], [], []

        async def ping(ips):
            self.preguntados.append(list(ips))
            return self.vivos & set(ips)

        async def rdp(ip):
            self.mirados.append(ip)
            return ip in self.rdp
        for nombre, falso in (("ping", ping), ("rdp_abierto", rdp), ("envia_wol", lambda mac, ip: self.wol.append((mac, ip)))):
            p = mock.patch.object(red, nombre, falso)
            p.start()
            self.addCleanup(p.stop)
        self.ahora = 1000.0
        reloj = SimpleNamespace(time=lambda: self.ahora, monotonic=lambda: self.ahora)
        for modulo in ("app.tablero.time", "app.maquinas.time"):        # solo ahí: asyncio sigue con el suyo
            p = mock.patch(modulo, reloj)
            p.start()
            self.addCleanup(p.stop)
        self.q = m.Maquinas(EQUIPOS, "A-02")

    async def pasa(self, segundos):
        self.ahora += segundos
        await self.q.ronda()
        return self.q.tablero.estado("A-02")

    async def test_solo_se_toca_el_real(self):
        for e in EQUIPOS:
            self.q.enciende(e)
        await self.pasa(5)
        self.assertEqual(self.wol, [("02:00:00:00:00:02", "192.0.2.2")])
        self.assertEqual(self.preguntados, [["192.0.2.2"]])
        self.q.reinicia_simulados()
        self.assertEqual(self.q.tablero.estado("A-02"), "arrancando")       # reiniciar no lo cambia

    async def test_arranque_completo(self):
        self.assertTrue(self.q.enciende("A-02"))
        self.assertFalse(self.q.enciende("A-02"))
        self.assertEqual(await self.pasa(30), "arrancando")
        self.assertEqual(len(self.wol), 1)
        await self.pasa(31)
        await self.pasa(5)
        self.assertEqual(len(self.wol), 2)                                  # se repite una vez, no más
        self.vivos = {"192.0.2.2"}
        self.assertEqual(await self.pasa(5), "encendido")
        self.rdp = {"192.0.2.2"}
        self.assertEqual(await self.pasa(5), "listo")
        veces = len(self.mirados)
        await self.pasa(5)
        self.assertEqual(len(self.mirados), veces)                          # ya listo, no se toca el 3389

    async def test_no_arranca_y_luego_si(self):
        self.q.enciende("A-02")
        self.assertEqual(await self.pasa(299), "arrancando")
        self.assertEqual(await self.pasa(2), "fallo")
        self.assertEqual(await self.pasa(5), "fallo")
        self.vivos = {"192.0.2.2"}
        self.assertEqual(await self.pasa(5), "encendido")

    async def test_se_apaga(self):
        self.vivos = self.rdp = {"192.0.2.2"}
        self.assertEqual(await self.pasa(5), "listo")                       # encendido por otra vía
        self.vivos = set()
        self.assertEqual([await self.pasa(5) for _ in range(3)], ["listo", "listo", "apagado"])

    async def test_sin_escritorio_remoto_no_insiste(self):
        self.vivos = {"192.0.2.2"}
        for _ in range(36):
            await self.pasa(5)
        antes = len(self.mirados)
        for _ in range(24):
            await self.pasa(5)
        self.assertEqual(len(self.mirados) - antes, 2)                      # de cada 5 s a cada minuto

    async def test_ajustes(self):
        with self.assertRaises(ValueError):
            m.Maquinas(EQUIPOS, "A-09")
        self.assertEqual(m.Maquinas(EQUIPOS, "todos").reales, list(EQUIPOS))
        self.assertEqual(m.Maquinas(EQUIPOS, "").reales, [])


class Wol(unittest.TestCase):
    def test_difusion(self):
        self.assertEqual(red.difusion("10.0.72.125"), "10.0.72.255")
        self.assertEqual(red.difusion("10.0.32.120"), "10.0.32.255")


if __name__ == "__main__":
    unittest.main()
