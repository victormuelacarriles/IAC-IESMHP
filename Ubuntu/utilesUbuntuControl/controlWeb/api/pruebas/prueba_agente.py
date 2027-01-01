"""El agente y la consulta de quién hay, sin SSH: no entra en ningún equipo.
Uso, desde api/:  python -m unittest pruebas/prueba_agente.py"""
import asyncio
import json
import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

CARPETA = tempfile.mkdtemp()
Path(CARPETA, "macs.csv").write_text("02:00:00:00:00:05,A-05,125,\n02:00:00:00:00:06,OTRA-06,126,\n", encoding="utf-8")
Path(CARPETA, "Ubuntu/utilesUbuntuControl/homeAlumno").mkdir(parents=True)
Path(CARPETA, "Ubuntu/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py").write_text(
    'DATOS_USUARIOS = [["ANA", "A-05", "", "", "Ana Ozores", "A"], ["profe", "A-05", "", "", "P", "P"], ["Profe2", "OTRA-99", "", "", "P", " p "], ["usuario", "A-05", "", "", "U", "A"]]\n',
    encoding="utf-8")
os.environ |= {"CW_DATOS": CARPETA, "CW_AULAS": "A=192.0.2", "CW_CUENTAS_LOCALES": "usuario"}
from app import agente, equipo, gente  # noqa: E402
from app.tablero import Tablero  # noqa: E402
from app.tipos import Persona  # noqa: E402

FIN = {"fin": True}


class Interpreta(unittest.TestCase):
    def ve(self, *lineas):
        return agente.interpreta("\n".join(x if isinstance(x, str) else json.dumps(x) for x in lineas), {"usuario"})

    def test_gente(self):
        r = self.ve({"gente": [{"usuario": "ana", "como": ["SSH", "RDP", "raro"]}, {"usuario": "luis", "como": []},
                               {"usuario": "usuario", "como": []}]}, "un aviso cualquiera", FIN)
        self.assertEqual(r, {"gente": [{"usuario": "ana", "como": ["RDP", "SSH"]}, {"usuario": "luis", "como": []}]})
        r = self.ve({"gente": [{"usuario": "usuario", "como": ["local"]}]}, FIN)
        self.assertEqual(r["gente"], [{"usuario": "usuario", "como": ["local"]}])

    def test_ficha(self):
        r = self.ve({"ficha": {"sesiones": [{"usuario": "ana", "como": "RDP"}], "perfiles": ["ana", "usuario"], "cpu": {}}}, FIN)
        self.assertEqual(r["ficha"]["perfiles"], ["ana"])

    def test_resultado(self):
        nadie, orden = {"gente": []}, {"orden": True}
        self.assertEqual(self.ve(nadie, {"resultado": "ocupado"}, FIN)["resultado"], "ocupado")
        self.assertEqual(self.ve(nadie, orden, {"resultado": "hecho"}, FIN)["resultado"], "hecho")
        self.assertEqual(self.ve(nadie, orden)["resultado"], "hecho")         # se ha cortado al apagarse
        r = self.ve(nadie, orden, {"resultado": "negado", "detalle": "VMware", "forzable": True}, FIN)
        self.assertEqual((r["resultado"], r["detalle"], r["forzable"]), ("negado", "VMware", True))

    def test_lo_que_no_se_entiende(self):
        for mala in ((), ({"gente": []},), ('{"gente": [',), ({"gente": [{"usuario": "a"}]}, FIN), ({"ficha": 3}, FIN),
                     ({"gente": 3}, FIN), ("3", "[1]")):
            self.assertEqual(self.ve(*mala), {"error": "respuesta"}, mala)


class Equipo(unittest.TestCase):
    """Lo que se ejecuta en el equipo, sin ejecutar nada."""
    def setUp(self):
        self.sesiones, self.actualiza, self.ordenes = [{"usuario": "ana", "como": "RDP"}], None, []
        self.codigo, self.bloqueos = 0, []

        def run(orden, **_):
            self.ordenes.append(orden)
            return SimpleNamespace(returncode=self.codigo, stdout=b"Access denied")
        for nombre, falso in (("sesiones", lambda: self.sesiones), ("perfiles", lambda: ["ana", "luis"]), ("bloqueos", lambda: self.bloqueos),
                              ("actualizando", lambda: self.actualiza), ("subprocess", SimpleNamespace(
                                  run=run, PIPE=None, DEVNULL=None, STDOUT=None, TimeoutExpired=TimeoutError))):
            p = mock.patch.object(equipo, nombre, falso)
            p.start()
            self.addCleanup(p.stop)

    def manda(self, *avisados, orden="apaga", forzar=False):
        r = {}
        for x in equipo.ordena(orden, set(avisados), forzar):
            r |= x
        return r

    def test_no_sin_avisar(self):
        r = self.manda("luis")
        self.assertEqual((r["resultado"], self.ordenes), ("ocupado", []))
        self.assertEqual(r["gente"], [{"usuario": "ana", "como": ["RDP"]}, {"usuario": "luis", "como": []}])

    def test_ordenes(self):
        self.assertEqual(self.manda("ana")["resultado"], "hecho")
        self.manda("ana", orden="reinicia", forzar=True)
        self.assertEqual(self.ordenes, [["systemctl", "poweroff"], ["systemctl", "reboot", "-i"]])

    def borra(self, usuario="luis", uid=1500, programas=(), montado=(), rutas=None, falla=False):
        """Con todo fingido: devuelve la respuesta y los cambios de nombre que habría hecho."""
        self.codigo, cambios, r = int(falla), [], {}
        programas = list(programas)
        ruta = "/home/luis" if rutas is None else rutas
        so = SimpleNamespace(stat=lambda *_, **k: SimpleNamespace(st_uid=uid), rename=lambda a, b: cambios.append((a, b)),
                             path=SimpleNamespace(exists=lambda _: False))
        with mock.patch.multiple(equipo, os=so, suyas=lambda _: [ruta] if isinstance(ruta, str) else ruta, restos=lambda: ["/home/.borrando-x"],
                                 nombre_de=lambda u: "luis" if u == 1500 else "otro",
                                 procesos_de=lambda _: programas.pop(0) if programas else set(), montado_en=lambda _: list(montado), manda=lambda *_, **__: ""):
            for x in equipo.borra(usuario):
                r |= x
        return r, cambios

    def test_borra(self):
        r, cambios = self.borra(programas=[{"systemd"}, {"systemd"}])         # sus servicios se paran
        self.assertEqual((r["resultado"], r["acabado"]), ("hecho", True))
        self.assertEqual(cambios[0][0], "/home/luis")
        self.assertTrue(cambios[0][1].startswith("/home/.borrando-luis-"))
        self.assertEqual(self.ordenes[0][-5:], ["rm", "-rf", "--one-file-system", "--", "/home/.borrando-x"])

    def test_borra_nada_si_hay_dudas(self):
        for texto, caso in (("no tiene carpeta", {"rutas": []}), ("más de una", {"rutas": ["/home/a", "/home/b"]}),
                            ("no es suya", {"uid": 0}), ("no es suya", {"uid": 1501}), ("virtuales", {"programas": [{"vmware-vmx"}]}),
                            ("programas en marcha: nano", {"programas": [{"nano"}] * 3}), ("otra unidad", {"montado": ["/home/luis/NAS"]})):
            r, cambios = self.borra(**caso)
            self.assertEqual((r["resultado"], cambios, self.ordenes), ("negado", [], []), caso)
            self.assertIn(texto, r["detalle"])
        self.sesiones = [{"usuario": "luis", "como": "abierta"}]
        r, cambios = self.borra()
        self.assertEqual((r["resultado"], cambios, self.ordenes), ("ocupado", [], []))

    def test_borra_y_no_arranca(self):
        r, cambios = self.borra(falla=True)                                   # se le devuelve la carpeta
        self.assertEqual((r["resultado"], cambios[1]), ("negado", cambios[0][::-1]))

    def test_montado_en(self):
        datos = "1 2 0:1 / /home rw - zfs a rw\n2 1 0:2 / /home/ana/mi\\040nas rw - cifs b rw\n3 1 0:3 / /home/anabel rw - zfs c rw"
        with mock.patch.object(equipo, "lee", lambda _: datos):
            self.assertEqual(equipo.montado_en("/home/ana"), ["/home/ana/mi nas"])
            self.assertEqual(equipo.montado_en("/home/anabel"), ["/home/anabel"])

    def test_impedido(self):
        self.codigo, self.bloqueos = 1, [{"quien": "VMware", "motivo": "VM abiertas"}]
        r = self.manda("ana")
        self.assertEqual((r["resultado"], r["forzable"], r["detalle"]), ("negado", True, "lo impide VMware (VM abiertas)"))
        self.bloqueos = []
        r = self.manda("ana")
        self.assertEqual((r["forzable"], r["detalle"]), (False, "Access denied"))

    def test_actualizando_ni_forzando(self):
        self.actualiza = 200_000
        r = self.manda("ana", forzar=True)
        self.assertEqual((r["resultado"], r["forzable"], self.ordenes), ("negado", False, []))
        self.assertIn("2 días y parece colgada", r["detalle"])

    def test_arbol(self):
        M = 2**20
        du = {"/home/ana/a/b": 30 * M, "/home/ana/a/c": 2 * M, "/home/ana/a": 40 * M, "/home/ana/x": 1000, "/home/ana": 50 * M}
        a = equipo.arbol("".join(f"{t}\t{r}\0" for r, t in du.items()), "/home/ana")
        self.assertEqual((a["nombre"], a["otras"], a["tam_otras"], a["sueltos"]), ("ana", 1, 1000, 10 * M - 1000))
        hija, = a["hijas"]
        self.assertEqual((hija["nombre"], [h["nombre"] for h in hija["hijas"]], hija["otras"], hija["sueltos"]), ("a", ["b"], 1, 8 * M))
        self.assertIsNone(equipo.arbol("", "/home/ana"))
        self.assertEqual(equipo.carpetas("root"), {"carpetas": None, "motivo": "no_tiene"}) if os.path.isdir("/home") else None
        self.assertEqual(agente.interpreta(json.dumps({"carpetas": a}) + '\n{"fin": true}', set())["carpetas"]["hijas"][0]["tam"], 40 * M)

    def test_instalado(self):
        dpkg = ("ii |dpkg|1.23\nii |code|1.107.1-1765982436\nii |virtualbox-7.2|7.2.4-170995~Ubuntu~resolute\n"
                "ii |virtualbox-guest-utils|7.0.16\nrc |flatpak|1.16.1-1\n")
        salida = {"dpkg-query": dpkg, "vmware": "VMware Workstation 26.0.1 build-1234567\n"}
        with mock.patch.multiple(equipo, manda=lambda o, *_, **__: salida.get(o, ""), lee=lambda _: "", _lista=lambda _: ["a", "b"]):
            self.assertEqual(equipo.instalado(), {"vmware": "26.0.1", "virtualbox": "7.2.4", "vscode": "1.107.1", "flatpak": "", "flatpak_apps": 2})
            salida = {"dpkg-query": "ii |dpkg|1.23\nii |virtualbox|1:7.0.16-dfsg-2\nii |flatpak|1.16.1-1\n"}
            self.assertEqual([equipo.instalado()[k] for k in ("vmware", "virtualbox", "vscode", "flatpak")], ["", "7.0.16", "", "1.16.1"])
            salida = {}
            self.assertIsNone(equipo.instalado())

    def test_mas_reciente(self):
        ahora = equipo.time.time()
        self.assertEqual(equipo.mas_reciente(f"100.5\n{ahora + 9e6}\n2000.1234\n"), 2000)
        self.assertEqual(equipo.mas_reciente(""), 0)

    def test_administracion(self):
        self.assertEqual([u for u in ("root", "administrador", "admceiab", "x-admin", "ana") if not equipo.de_administracion(u)],
                         ["admceiab", "ana"])


class Ordenes(unittest.IsolatedAsyncioTestCase):
    async def prueba(self, peticion, respuesta=(0, '{"fin": true}\n', "")):
        a, self.ssh = agente.Agente(), []

        async def ssh(*argumentos, entrada=None, tope=0):
            self.ssh.append(argumentos)
            return respuesta
        with mock.patch.object(a, "_ssh", ssh):
            return await a.atiende(peticion)

    async def test_solo_equipos_y_ordenes_conocidos(self):
        for mala in ({}, {"orden": "consulta"}, {"orden": "borra", "equipo": "A-05"},
                     {"orden": "consulta", "equipo": "192.0.2.125"}, {"orden": "consulta", "equipo": "OTRA-06"},
                     {"orden": "apaga", "equipo": "A-05", "avisados": ["a b"]},
                     {"orden": "apaga", "equipo": "A-05", "avisados": [1]}, {"orden": "carpetas", "equipo": "A-05"},
                     {"orden": "carpetas", "equipo": "A-05", "usuario": "a b"}):
            self.assertEqual(await self.prueba(mala), {"error": "peticion"}, mala)
            self.assertEqual(self.ssh, [])

    async def test_orden_entrecomillada(self):
        await self.prueba({"orden": "apaga", "equipo": "A-05", "avisados": ["ana", "$(reboot);"]})
        envio = '{"orden": "apaga", "avisados": ["ana", "$(reboot);"], "forzar": false}'
        self.assertEqual(self.ssh, [("root@192.0.2.125", f"python3 -I - '{envio}'")])

    async def test_ficha_y_reinicio(self):
        await self.prueba({"orden": "ficha", "equipo": "A-05", "completa": True, "forzar": True})
        self.assertIn('\'{"orden": "ficha", "completa": true}\'', self.ssh[0][1])
        r = await self.prueba({"orden": "reinicia", "equipo": "A-05", "forzar": True}, (255, '{"gente": []}\n{"orden": true}\n', ""))
        self.assertEqual(r["resultado"], "hecho")
        self.assertIn('"forzar": true', self.ssh[0][1])
        self.assertEqual(self.ssh[1], ("-O", "exit", "root@192.0.2.125"))    # la conexión ya no vale

    async def test_no_borra_a_profesores(self):
        for quien in ("profe", "profe2", "usuario", "ANA", "../ana", ".ana", "", None):
            self.assertEqual(await self.prueba({"orden": "borra", "equipo": "A-05", "usuario": quien}), {"error": "peticion"}, quien)
            self.assertEqual(self.ssh, [])
        r = await self.prueba({"orden": "borra", "equipo": "A-05", "usuario": "ana", "forzar": True},
                              (0, '{"orden": true, "resultado": "hecho", "acabado": false}\n{"acabado": true}\n{"fin": true}\n', ""))
        self.assertEqual((r, self.ssh[0][1]), ({"resultado": "hecho", "acabado": True}, 'python3 -I - \'{"orden": "borra", "usuario": "ana"}\''))

        await self.prueba({"orden": "borra", "equipo": "A-05", "usuario": "antiguo"})      # no está en la lista
        self.assertEqual(len(self.ssh), 1)
        with mock.patch.object(agente, "lee_filas", lambda _: [["ana", "A-05", "", "", "Ana", "A"]]), self.assertRaises(ValueError):
            await self.prueba({"orden": "borra", "equipo": "A-05", "usuario": "ana"})

    async def test_errores(self):
        for texto, error in (("root@x: Permission denied (publickey).", "permiso"),
                             ("Host key verification failed.", "clave"), ("No route to host", "conexion")):
            r = await self.prueba({"orden": "consulta", "equipo": "A-05"}, (255, "", texto))
            self.assertEqual(r["error"], error)


class QuienHay(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.tablero, self.veces, self.respuesta = Tablero(["A-05"]), 0, {"gente": [{"usuario": "ana", "como": ["RDP"]}]}

        async def consulta(_equipo):
            self.veces += 1
            return self.respuesta
        self.g = gente.Gente(SimpleNamespace(tablero=self.tablero, consulta=consulta),
                             SimpleNamespace(personas={"ana": Persona("ana", "Ana Ozores", "A", ())}))
        self.ahora = 1000.0
        p = mock.patch("app.gente.time", SimpleNamespace(monotonic=lambda: self.ahora))
        p.start()
        self.addCleanup(p.stop)

    async def pasa(self, segundos):
        self.ahora += segundos
        self.g.vuelta()
        await asyncio.sleep(0.01)
        return self.tablero.gente("A-05")

    async def test_solo_si_esta_encendido_y_lo_mira_un_profesor(self):
        self.tablero.pon("A-05", "listo")
        self.tablero.suscribe(set())                                          # un alumno
        self.assertIsNone(await self.pasa(5))
        self.assertEqual(self.veces, 0)
        s = self.tablero.suscribe({"A-05"})
        self.assertEqual(await self.pasa(5), {"gente": [{"usuario": "ana", "nombre": "Ana O", "como": ["RDP"]}]})
        self.assertEqual(s.pendientes, {"A-05"})
        await self.pasa(20)
        self.assertEqual(self.veces, 1)
        await self.pasa(11)
        self.assertEqual(self.veces, 2)
        self.tablero.olvida(s)
        self.assertIsNone(await self.pasa(100))                               # sin nadie mirando, se olvida
        self.assertEqual(self.veces, 2)

    async def test_apagado_no_hay_nadie(self):
        self.tablero.suscribe({"A-05"})
        self.tablero.pon("A-05", "listo")
        await self.pasa(0)
        self.tablero.pon("A-05", "apagando")
        self.assertIsNone(await self.pasa(60))
        self.assertEqual(self.veces, 1)

    async def test_fallos(self):
        self.tablero.suscribe({"A-05"})
        self.tablero.pon("A-05", "encendido")
        self.respuesta = {"error": "conexion"}                                # aún arrancando: no se dice nada
        self.assertEqual([await self.pasa(11) for _ in range(2)], [None, None])
        self.assertIn("SSH", (await self.pasa(11))["aviso"])
        self.respuesta = {"error": "permiso"}
        await self.pasa(31)
        antes = self.veces
        await self.pasa(500)
        self.assertEqual(self.veces, antes)                                   # no insiste
        await self.pasa(101)
        self.assertEqual(self.veces, antes + 1)

    async def test_sin_agente(self):
        with mock.patch.object(gente, "RUTA", CARPETA + "/no-existe"):
            self.assertEqual(await gente.pide("consulta", "A-05"), {"error": "agente"})


if __name__ == "__main__":
    unittest.main()
