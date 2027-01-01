"""Usuarios reales: lectura de los ficheros del repositorio y respuestas de Kerberos (con un kinit falso).
Uso, desde api/:  python -m unittest pruebas/prueba_real.py"""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[5]
os.environ |= {
    "CW_USUARIOS": "reales", "CW_EQUIPOS_REALES": "", "CW_SOLO_USUARIOS": "vmuela smrv30",
    "CW_DATOS": str(REPO), "CW_AULAS": "SMRD=10.0.32 IABD=10.0.72", "CW_REINO": "IESMHP.LOCAL",
    "CW_KDC": "192.0.2.1 192.0.2.2", "CW_KRB5": str(Path(tempfile.mkdtemp()) / "krb5.conf"),
}
from fastapi.testclient import TestClient  # noqa: E402

from app import comun, main, real  # noqa: E402


class Real(unittest.TestCase):
    def setUp(self):
        main.intentos._fallos.clear()
        ctx = TestClient(main.app, base_url="https://10.0.32.252")
        self.c = ctx.__enter__()
        self.addCleanup(ctx.__exit__, None, None, None)

    def entra(self, usuario, error="", clave="Cl4ve ñ"):
        r = subprocess.CompletedProcess([], 1 if error else 0, error.encode())
        with mock.patch.object(real.subprocess, "run", return_value=r) as self.kinit:
            return self.c.post("/api/sesion", json={"usuario": usuario, "clave": clave})

    def test_ficheros_del_repositorio(self):
        d = comun.directorio
        self.assertEqual(len(d.equipos), 40)
        self.assertEqual((d.equipos["IABD-05"].ip, d.equipos["IABD-05"].mac), ("10.0.72.125", "d8:bb:c1:38:93:b1"))
        self.assertEqual(d.personas["vmuela"].equipos, ("SMRD-18", "IABD-16"))
        self.assertEqual(d.personas["vmuela"].tipo, "P")
        self.assertEqual(d.personas["smrv30"].tipo, "A")
        self.assertNotIn("-", d.personas)                      # filas comentadas
        self.assertIsNone(d.recarga())                         # sin cambios, no relee

    def test_contradicciones(self):
        personas, equipos, avisos = real.une({"A-01": ("1", "m")}, [["X", "A-99", "", "", "N", "A"], ["Y", "A-01", "", "", " Y  Z ", "A"]])
        self.assertEqual((list(personas), personas["y"].nombre, len(avisos)), (["y"], "Y Z", 1))

    def test_entra_y_la_clave_no_va_en_la_orden(self):
        r = self.entra("VMuela@iesmhp.local")
        self.assertEqual(r.status_code, 200)
        self.assertEqual([a["id"] for a in r.json()["aulas"]], ["SMRD", "IABD"])
        orden, kw = self.kinit.call_args
        self.assertEqual(orden[0][-1], "vmuela@IESMHP.LOCAL")
        self.assertNotIn("Cl4ve", " ".join(orden[0]) + str(kw["env"]))
        self.assertEqual(kw["input"], "Cl4ve ñ\n".encode())

    def test_respuestas(self):
        for error, codigo in (("kinit: Password incorrect while getting initial credentials", 401),
                              ("kinit: Client's credentials have been revoked while getting", 403),
                              ("Password expired.  You must change it now.\nkinit: Cannot read password", 403),
                              ("kinit: Cannot contact any KDC for realm", 503), ("kinit: algo nuevo", 503)):
            self.assertEqual(self.entra("vmuela", error).status_code, codigo, error)

    def test_sin_llegar_al_ad(self):
        self.assertEqual(self.entra("smrv01").status_code, 403)          # fuera de la lista de pruebas
        self.kinit.assert_not_called()
        with mock.patch.object(main, "SOLO", set()):
            for usuario, clave in (("nadie", "x"), ("-k", "x"), ("vmuela", "a\nb")):
                self.assertEqual(self.entra(usuario, clave=clave).status_code, 401)
                self.kinit.assert_not_called()

    def test_limite(self):
        for _ in range(4):
            self.assertEqual(self.entra("vmuela", "Password incorrect").status_code, 401)
        self.assertEqual(self.entra("vmuela").status_code, 429)
        self.kinit.assert_not_called()

    def test_alumno(self):
        r = self.entra("SMRV30")
        self.assertEqual(r.json()["aulas"], [])
        self.assertEqual(self.c.post("/api/encendido", json={"equipos": ["SMRD-18"]}).status_code, 403)
        self.assertEqual(self.c.post("/api/simulacion/reinicia").status_code, 403)

    def test_quitar_a_alguien_cierra_su_sesion(self):
        self.entra("vmuela")
        with mock.patch.object(comun.directorio, "personas", {}):
            self.assertEqual(self.c.get("/api/sesion").status_code, 401)


if __name__ == "__main__":
    unittest.main()
