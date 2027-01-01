"""Permisos, sesión y límites.  Uso, desde api/:  python -m unittest pruebas/prueba_api.py"""
import os
import unittest

os.environ |= {"CW_USUARIOS": "simulados", "CW_EQUIPOS_REALES": "", "CW_SOLO_USUARIOS": ""}
from fastapi.testclient import TestClient  # noqa: E402

from app import comun, main  # noqa: E402
from app.sesiones import FALLOS_IP, FALLOS_USUARIO, Intentos  # noqa: E402


class Api(unittest.TestCase):
    def setUp(self):
        main.intentos._fallos.clear()
        ctx = TestClient(main.app, base_url="https://10.0.32.252")
        self.c = ctx.__enter__()
        self.addCleanup(ctx.__exit__, None, None, None)
        comun.maquinas.reinicia_simulados()

    def entra(self, usuario, clave="prueba"):
        return self.c.post("/api/sesion", json={"usuario": usuario, "clave": clave})

    def enciende(self, *equipos, **kw):
        return self.c.post("/api/encendido", json={"equipos": equipos}, **kw)

    def test_sin_identificar(self):
        self.assertEqual(self.c.get("/api/sesion").status_code, 401)
        self.assertEqual(self.c.get("/api/encendido/eventos").status_code, 401)
        self.assertEqual(self.enciende("SMRD-07").status_code, 401)
        self.assertEqual(self.c.post("/api/simulacion/reinicia").status_code, 401)

    def test_entrada(self):
        self.assertEqual(self.entra("alumna", "mala").status_code, 401)
        self.assertEqual(self.entra("alumna", "").status_code, 400)
        self.assertEqual(self.entra("nadie").status_code, 401)
        r = self.entra(" ALUMNA@iesmhp.local ")
        self.assertEqual(r.status_code, 200)
        galleta = r.headers["set-cookie"].lower()
        for trozo in ("httponly", "secure", "samesite=strict"):
            self.assertIn(trozo, galleta)
        self.assertEqual(self.c.get("/api/sesion").json()["usuario"], "alumna")
        self.assertEqual(self.c.delete("/api/sesion").status_code, 204)
        self.assertEqual(self.c.get("/api/sesion").status_code, 401)

    def test_alumno_solo_lo_suyo(self):
        datos = self.entra("alumna").json()
        self.assertEqual(datos["aulas"], [])
        self.assertNotIn("usuarios", datos["equipos"][0])
        self.assertEqual(self.enciende("SMRD-08").status_code, 403)
        self.assertEqual(self.enciende("SMRD-07", "SMRD-08").status_code, 403)
        self.assertEqual(comun.maquinas.tablero.estado("SMRD-07"), "apagado")
        self.assertEqual(self.enciende("SMRD-07").json(), {"encendiendo": ["SMRD-07"]})
        self.assertEqual(self.enciende("SMRD-07").json(), {"encendiendo": []})

    def test_profesor_solo_sus_aulas(self):
        datos = self.entra("profesor").json()
        self.assertEqual([a["id"] for a in datos["aulas"]], ["IABD"])
        self.assertEqual(len(datos["aulas"][0]["equipos"]), 21)
        self.assertEqual(self.enciende("IABD-01", "IABD-02").status_code, 200)
        self.assertEqual(self.enciende("SMRD-01").status_code, 403)
        self.assertEqual(self.enciende("OTRO-01").status_code, 403)

    def test_otra_pagina_no_puede_ordenar(self):
        self.entra("alumna")
        self.assertEqual(self.enciende("SMRD-07", headers={"Origin": "https://malo.example"}).status_code, 403)
        self.assertEqual(self.enciende("SMRD-07", headers={"Origin": "https://10.0.32.252"}).status_code, 200)

    def test_limite_de_intentos(self):
        for _ in range(FALLOS_USUARIO):
            self.assertEqual(self.entra("alumna", "mala").status_code, 401)
        self.assertEqual(self.entra("alumna").status_code, 429)
        self.assertEqual(self.entra("profesora").status_code, 200)

    def test_intentos_por_ip(self):
        i = Intentos()
        for n in range(FALLOS_IP):
            self.assertEqual(i.apunta(f"u{n}", "1"), 0)
        self.assertGreater(i.apunta("otro", "1"), 0)
        self.assertEqual(i.apunta("otro", "2"), 0)

    def test_intentos_acertar_y_no_contar(self):
        i = Intentos()
        for _ in range(FALLOS_USUARIO * 3):          # un fallo del servidor no cuenta
            self.assertEqual(i.apunta("u", "1"), 0)
            i.borra("u", "1", todos=False)
        for _ in range(FALLOS_USUARIO - 1):
            i.apunta("u", "1")
        self.assertEqual(i.apunta("u", "1"), 0)
        i.borra("u", "1", todos=True)                # acertar borra los anteriores
        self.assertEqual(i.apunta("u", "1"), 0)


if __name__ == "__main__":
    unittest.main()
