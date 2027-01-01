"""Permisos, sesión, límites y apagado.  Uso, desde api/:  python -m unittest pruebas/prueba_api.py"""
import os
import unittest

os.environ |= {"CW_USUARIOS": "simulados", "CW_EQUIPOS_REALES": "", "CW_SOLO_USUARIOS": "", "CW_CUENTAS_LOCALES": "usuario"}
from fastapi.testclient import TestClient  # noqa: E402

from app import comun, gente, main  # noqa: E402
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

    def test_nombres_abreviados(self):
        for nombre, corto in (("Ana Ozores Ruiz", "Ana OR"), ("Ana", "Ana"), ("Ana de la Fuente del Río", "Ana FR"), ("", "")):
            self.assertEqual(comun.Persona("x", nombre, "A", ()).corto, corto)
        texto = self.entra("profesora").text                                 # los apellidos no salen del servidor
        self.assertIn("Sancho P", texto)
        for apellido in ("Panza", "Moliner", "Ozores"):
            self.assertNotIn(apellido, texto)

    def test_profesor_solo_sus_aulas(self):
        datos = self.entra("profesor").json()
        self.assertEqual([a["id"] for a in datos["aulas"]], ["IABD"])
        self.assertEqual(len(datos["aulas"][0]["equipos"]), 21)
        self.assertEqual(self.enciende("IABD-01", "IABD-02").status_code, 200)
        self.assertEqual(self.enciende("SMRD-01").status_code, 403)
        self.assertEqual(self.enciende("OTRO-01").status_code, 403)

    def apaga(self, *equipos, reiniciar=False, forzar=(), **avisados):
        return self.c.post("/api/encendido/apaga", json={"reiniciar": reiniciar, "forzar": forzar,
            "equipos": equipos, "avisados": {k.replace("_", "-"): v for k, v in avisados.items()}})

    def test_reiniciar_y_forzar(self):
        self.entra("profesora")
        estado = comun.maquinas.tablero.estado
        self.assertEqual(self.apaga("IABD-00", reiniciar=True).json()["apagando"], ["IABD-00"])
        self.assertEqual(estado("IABD-00"), "reiniciando")
        r = self.apaga("SMRD-11", "IABD-05", SMRD_11=["sim04"], IABD_05=["antiguo5"]).json()
        self.assertEqual({e: f["forzable"] for e, f in r["fallidos"].items()}, {"SMRD-11": True, "IABD-05": False})
        r = self.apaga("SMRD-11", "IABD-05", forzar=["SMRD-11", "IABD-05"], SMRD_11=["sim04"], IABD_05=["antiguo5"]).json()
        self.assertEqual((r["apagando"], list(r["fallidos"])), (["SMRD-11"], ["IABD-05"]))    # una actualización, nunca
        self.assertEqual(estado("IABD-05"), "listo")

    def test_carpetas(self):
        ruta = "/api/encendido/carpetas/"
        self.assertEqual(self.c.get(ruta + "IABD-04/sim34").status_code, 401)
        self.entra("alumno")
        self.assertEqual(self.c.get(ruta + "SMRD-09/alumno").status_code, 409)   # apagado
        self.assertEqual(self.c.get(ruta + "SMRD-03/alumno").status_code, 403)
        self.entra("sim09")
        self.assertEqual(self.c.get(ruta + "SMRD-03/sim01").status_code, 403)    # en su equipo, pero de otro
        self.assertEqual(self.c.get(ruta + "SMRD-03/sim09").json()["nombre"], "sim09")
        self.entra("profesor")
        self.assertEqual(self.c.get(ruta + "SMRD-03/sim09").status_code, 403)
        self.assertEqual(self.c.get(ruta + "IABD-01/antiguo1").status_code, 409)
        self.assertEqual(self.c.get(ruta + "IABD-04/otro").status_code, 404)
        r = self.c.get(ruta + "IABD-04/sim34").json()
        self.assertEqual(r["hijas"][0]["hijas"][0]["nombre"], "Windows 11 x64")
        self.assertGreater(r["reciente"], 1e9)

    def borra(self, equipo, usuario, confirmacion=None):
        return self.c.post("/api/encendido/borra-perfil", json={"equipo": equipo, "usuario": usuario,
                                                                "confirmacion": usuario if confirmacion is None else confirmacion})

    def test_borrar_perfil(self):
        perfiles = lambda: [u for u, _ in comun.maquinas._simulados._gente["SMRD-03"]]
        self.assertEqual(self.borra("SMRD-03", "sim01").status_code, 401)
        self.entra("sim09")
        self.assertEqual(self.borra("SMRD-03", "sim09").status_code, 403)    # un alumno, ni el suyo
        self.entra("profesor")
        self.assertEqual(self.borra("SMRD-03", "sim01").status_code, 403)    # aula de otros
        self.entra("profesora")
        self.assertEqual(self.borra("SMRD-03", "profesor").status_code, 403)
        for mala in ("", "sim0", "sim09"):
            self.assertEqual(self.borra("SMRD-03", "sim01", mala).status_code, 400)
        self.assertEqual(self.borra("SMRD-01", "sim04").status_code, 409)    # apagado
        r = self.borra("SMRD-03", "sim09")
        self.assertEqual((r.status_code, "sesión abierta" in r.text), (409, True))
        self.assertEqual(perfiles(), ["sim09", "sim01", "antiguo3"])
        self.assertEqual(self.borra("SMRD-03", "sim01", " SIM01 ").json(), {"acabado": True, "incompleto": False})
        self.assertEqual(perfiles(), ["sim09", "antiguo3"])
        self.assertEqual(self.borra("SMRD-03", "sim01").status_code, 409)    # ya no tiene
        f = self.c.get("/api/encendido/ficha/SMRD-03").json()
        self.assertEqual([(p["usuario"], p["en_lista"]) for p in f["sesiones"] + f["perfiles"]], [("sim09", True), ("antiguo3", False)])
        self.assertEqual([p["borrable"] for p in f["sesiones"] + f["perfiles"]], [True, True])
        self.assertEqual(self.borra("SMRD-03", "antiguo3").status_code, 200) # no está en la lista: se permite
        self.assertEqual([gente.borrable(u, p) for u, p in (("usuario", None), ("x", None), ("x", comun.directorio.personas["profesor"]))],
                         [False, True, False])

    def test_ficha(self):
        ruta = "/api/encendido/ficha/"
        self.assertEqual(self.c.get(ruta + "SMRD-03").status_code, 401)
        self.entra("alumno")
        self.assertEqual(self.c.get(ruta + "SMRD-09").status_code, 409)      # el suyo, apagado
        self.assertEqual(self.c.get(ruta + "SMRD-03").status_code, 403)
        self.entra("profesor")
        self.assertEqual(self.c.get(ruta + "SMRD-03").status_code, 403)
        self.assertEqual(self.c.get(ruta + "OTRO-03").status_code, 403)
        self.assertEqual(self.c.get(ruta + "IABD-01").status_code, 409)      # apagado
        f = self.c.get(ruta + "IABD-04").json()
        self.assertEqual(f["sesiones"][0]["nombre"], "Horacio O")
        self.assertEqual(f["perfiles"], [])                                  # ya sale como sesión
        self.assertNotIn("discos", f)
        self.assertIn("discos", self.c.get(ruta + "IABD-04?completa=true").json())

    def test_apagar_solo_profesores_y_sus_aulas(self):
        self.assertEqual(self.apaga("SMRD-03").status_code, 401)
        self.entra("alumna")
        self.assertEqual(self.apaga("SMRD-07").status_code, 403)             # ni siquiera el suyo
        self.entra("profesor")
        self.assertEqual(self.apaga("IABD-00", "SMRD-03").status_code, 403)
        self.assertEqual(comun.maquinas.tablero.estado("IABD-00"), "listo")
        self.assertEqual(self.apaga("IABD-00", "IABD-01").json(),            # IABD-01 ya está apagado
                         {"apagando": ["IABD-00"], "ocupados": {}, "fallidos": {}})
        self.assertEqual(comun.maquinas.tablero.estado("IABD-00"), "apagando")

    def test_apagar_con_gente_hay_que_confirmarlo(self):
        self.entra("profesora")
        r = self.apaga("SMRD-03").json()
        self.assertEqual(r, {"apagando": [], "fallidos": {}, "ocupados": {
            "SMRD-03": [{"usuario": "sim09", "nombre": "Pablos S", "como": ["RDP"]}]}})
        self.assertEqual(self.apaga("SMRD-03", SMRD_03=["otro"]).json()["apagando"], [])
        self.assertEqual(comun.maquinas.tablero.estado("SMRD-03"), "listo")
        self.assertEqual(self.apaga("SMRD-03", SMRD_03=["sim09"]).json()["apagando"], ["SMRD-03"])
        self.assertEqual(self.apaga("IABD-04").json()["apagando"], [])       # una sesión abierta también cuenta

    def test_quien_hay_solo_lo_ve_el_profesor(self):
        t = comun.maquinas.tablero
        t.pon_gente("SMRD-03", {"gente": [{"usuario": "sim09", "nombre": "P", "como": ["RDP"]}]})
        alumna, profe = (comun.directorio.personas[u] for u in ("alumna", "profesor"))
        self.assertEqual(comun.equipos_a_cargo(alumna), [])
        self.assertNotIn("SMRD-03", comun.equipos_a_cargo(profe))
        self.assertNotIn("gente", t.foto(["SMRD-03"])["equipos"]["SMRD-03"])
        self.assertIn("gente", t.foto(["SMRD-03"], {"SMRD-03"})["equipos"]["SMRD-03"])
        t.pon_gente("SMRD-03", None)

    def test_ficha_de_un_alumno(self):
        self.entra("sim22")                                                  # en su equipo está conectado otro, sim04
        r = self.c.get("/api/encendido/ficha/SMRD-11?completa=true")
        f = r.json()
        self.assertNotIn("sim04", r.text)
        self.assertNotIn("198.51.100.77", r.text)                            # ni desde dónde
        self.assertNotIn("vmware-vmx", r.text)
        self.assertEqual((f["sesiones"], f["perfiles"], f["otros"]), ([], [], 1))
        self.assertEqual(f["programas"][0]["nombre"], "De otros usuarios")
        self.assertEqual(self.apaga("SMRD-11").status_code, 403)
        self.entra("sim09")
        f = self.c.get("/api/encendido/ficha/SMRD-03?completa=true").json()
        self.assertEqual(([s["usuario"] for s in f["sesiones"]], f["perfiles"], f["otros"]), (["sim09"], [], 0))
        self.assertEqual(f["programas"][0]["nombre"], "vmware-vmx")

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
