#!/usr/bin/env python3
# =============================================================================
#  supervision.py  —  supervisión del aula desde el Ubuntu del profesor
#
#  Lo lanza supervision.sh (ahí está la ayuda), que deja en el entorno las variables de
#  comun.sh. Usa el recolector y el visor del modo RDP: 1f-RecogeCapturas.py, 1f-Visor.html.
#
#  Hilos: uno busca equipos en la red cada SUPERVISION_BUSQUEDA s y, por cada equipo que
#  responde, uno entra cada RECOGIDA_INTERVALO s. Las conexiones SSH se reutilizan
#  (ControlMaster): para cada alumno es un solo inicio de sesión, no uno cada 10 s.
#
#  A un equipo que no está en el inventario no se le hace nada, salvo que sea un Live en
#  modo RDP (tiene /run/iac-modordp): entonces se recogen sus capturas.
# =============================================================================
import argparse
import asyncio
import contextlib
import fcntl
import importlib.util
import io
import itertools
import os
import pathlib
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

AQUI = pathlib.Path(__file__).resolve().parent
UBUNTU = AQUI.parents[1]
ISO = UBUNTU / "ISO" / "26.04"
espec = importlib.util.spec_from_file_location("recogida", ISO / "1f-RecogeCapturas.py")
recogida = importlib.util.module_from_spec(espec)
espec.loader.exec_module(recogida)

VAR = os.environ
RECOGIDA = int(VAR["RECOGIDA_INTERVALO"])
BUSQUEDA = int(VAR["SUPERVISION_BUSQUEDA"])
SIN_PROFESOR = int(VAR["SUPERVISION_SIN_PROFESOR"])
CAPTURAS_ALUMNO = VAR["DIR_CAPTURAS_LOCAL"]
AULAS = {"SMRD": VAR["RED_SMRD"], "SMRV": VAR["RED_SMRD"], "IABD": VAR["RED_IABD"], "ESO": VAR["RED_ESO"]}
CONTINUA = 3600           # s: una sesión que no se cerró bien se continúa si es de hace menos
REINTENTO = 30            # s para volver a probar en un equipo del aula que no deja entrar
REINTENTO_AJENO = 300     # lo mismo, si no es del aula
CIERRE = 45               # s como mucho para cerrar cada equipo
PROFESOR = re.sub(r"[^A-Za-z0-9._@-]", "_", f"{VAR.get('USER', 'profesor')}@{socket.gethostname()}")

# Lo que se ejecuta en cada equipo. Responde una línea «IAC|clase|usuario|estado|detalle|login»
# y, detrás, el tar con las capturas que faltan aquí. $modo:
#   sigue   da señales de vida al agente        cierra  lo para, si no hay otro profesor
#   borra   borra de ese equipo lo ya traído (solo si el agente está parado)
SITIO = f"""
export LC_ALL=C
if [ "$(id -u)" = 0 ]; then D=/run/iac-supervision; B={shlex.quote(CAPTURAS_ALUMNO)}; U=
else D="${{XDG_RUNTIME_DIR:-/run/user/$(id -u)}}/iac-supervision"; B="$HOME/.local/state/iac-capturas"; U=--user; fi
"""
REMOTO = recogida.MANDA + SITIO + r"""
modo="$1"; cuantas="$2"; edad="$3"; profe="$4"; sin_profesor="$5"
exec 3<&0
if [ -d /run/iac-modordp ]; then
    f=/run/iac-modordp/sesion
    u="$(sed -n 's/^usuario=//p' $f 2>/dev/null | head -n1)"
    echo "IAC|live|$u|$(sed -n 's/^tipo=//p' $f 2>/dev/null | head -n1)||"
    [ -n "$u" ] && ! grep -qx tipo=P $f && cd "$B" 2>/dev/null && manda "$cuantas" -path "./$u/*"
    exit 0
fi
activo() { systemctl $U is-active -q iac-supervision 2>/dev/null; }
if [ "$modo" = cierra ]; then
    rm -f "$D/profes/$profe"
    [ -n "$(find "$D/profes" -type f -newermt "-$sin_profesor seconds" 2>/dev/null)" ] \
        || systemctl $U stop iac-supervision 2>/dev/null
elif [ "$modo" = borra ]; then
    activo || { cd "$B" 2>/dev/null && gzip -dc <&3 | tr '\n' '\0' | xargs -0r rm -f -- \
        && find . -mindepth 1 -type d -empty -delete; }
    exit 0
fi
if activo; then
    [ "$modo" = cierra ] || touch "$D/profes/$profe"
    echo "IAC|activo|$(cat "$D/estado" 2>/dev/null || echo '||')"
else
    echo "IAC|parado||||"
fi
cd "$B" 2>/dev/null && manda "$cuantas" -newermt "@$(( $(date +%s) - edad ))"
"""
# Recibe por la entrada un tar.gz con el agente y lo arranca.
LANZA = SITIO + r"""
profe="$1"; ip2="$2"; intervalo="$3"; destello="$4"; sin_profesor="$5"
umask 022
mkdir -p "$D" && tar -xzf - -C "$D" --no-same-owner && chmod 600 "$D/usuarios" || exit 1
mkdir -pm 700 "$D/profes" && touch "$D/profes/$profe" || exit 1
exec systemd-run $U --quiet --collect --unit=iac-supervision -p Nice=10 -p TimeoutStopSec=15 \
    bash "$D/captura-alumno.sh" "$ip2" "$B" "$intervalo" "$destello" "$sin_profesor"
"""

# estado que manda el agente → (texto, color)
ESTADOS = {"ok": ("OK", "v"), "destello": ("OK, con destello", "a"), "bloqueada": ("pantalla bloqueada", "a"),
           "texto": ("en consola de texto: no se captura", "r"), "fallo": ("NO SE CAPTURA", "r"),
           "otro": ("NO ACCEDE a su cuenta", "r"), "": ("arrancando la captura…", "a")}
COLOR = {"v": "\x1b[32m", "a": "\x1b[33m", "r": "\x1b[1;31m", "t": "\x1b[2m"}


def lee_inventario(fichero):
    """[(grupo, equipo, ip, cuenta)] de un inventario de Ansible en formato INI.

    Un equipo que se repite en otro grupo ([AOD], [SOR]) hereda los datos que ya se le dieron."""
    lineas, equipos, grupo = [], {}, ""
    for linea in fichero.read_text(encoding="utf-8").splitlines():
        linea = re.split(r"\s[#;]|^[#;]", linea)[0].strip()
        if linea.startswith("["):
            grupo = linea.strip("[]")
        elif linea and ":" not in grupo:
            nombre, *resto = linea.split()
            equipos.setdefault(nombre, {}).update(par.split("=", 1) for par in resto if "=" in par)
            lineas.append((grupo, nombre))
    filas = [(g, n, equipos[n].get("ansible_host", n), equipos[n].get("ansible_user", "")) for g, n in lineas]
    return [f for f in filas if re.fullmatch(r"\d+(\.\d+){3}", f[2])]


def corta(ip):
    return ".".join(ip.split(".")[2:])


class Equipo(recogida.Origen):
    def __init__(self, ip, nombre, alumnos, recibidas):
        super().__init__(ip, recibidas)
        self.nombre = nombre        # el del inventario; vacío si no está
        self.alumnos = alumnos      # cuentas que se prueban si root no deja entrar
        self.cuenta = None          # la que ha funcionado
        self.saludo = None          # ubuntu, windows; None: no responde en el puerto 22
        self.rechaza = False
        self.proximo = 0.0          # no volver a entrar antes (time.monotonic)
        self.clase = ""             # live, instalado, ajeno
        self.usuario = self.login = self.estado = self.detalle = self.dicho = ""

    def reciente(self):
        return bool(self.contacto) and time.monotonic() - self.contacto < recogida.SIN_NOTICIAS


class Supervision:
    def __init__(self, op):
        self.op = op
        self.fin = threading.Event()
        self.equipos = {}
        self.sin_sitio = False
        self.lee_datos()
        self.prepara_carpeta()
        self.sockets = pathlib.Path(VAR.get("XDG_RUNTIME_DIR") or tempfile.mkdtemp()) / "iac-supervision"
        self.sockets.mkdir(mode=0o700, exist_ok=True)
        self.cerrojo = open(self.sockets / f"cerrojo-{self.aula}", "w")
        try:
            fcntl.flock(self.cerrojo, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            sys.exit(f"[ERR] Ya hay una supervisión de {self.aula} en marcha en este equipo.")
        self.abre_carpeta()
        self.recolector = recogida.Recolector(
            self.carpeta, self.usuarios, {corta(ip): n for ip, n in self.inventario.items()})
        shutil.copyfile(ISO / "1f-Visor.html", self.carpeta / "index.html")
        for ip in self.inventario:
            self.equipo(ip)

    # ── Datos de partida ─────────────────────────────────────────────────────
    def lee_datos(self):
        self.propias = set(re.findall(r"inet (\d+(?:\.\d+){3})", subprocess.run(
            ["ip", "-4", "-o", "addr"], capture_output=True, text=True).stdout))
        aula, ansible = self.op.aula, UBUNTU / "ansible"
        if not aula:
            aula = next((a for a, red in AULAS.items() if any(ip.startswith(red + ".") for ip in self.propias)), None)
            if not aula:
                sys.exit("[ERR] Este equipo no está en la red de ningún aula: di cuál (SMRD, IABD o ESO).")
        equipos = alumnos = []
        if aula.lower().endswith(".ini"):
            fichero = pathlib.Path(aula)
            if not fichero.is_file():
                sys.exit(f"[ERR] No existe {aula}.")
            self.aula = re.sub(r"[^A-Za-z0-9_-]", "_", fichero.stem)
            equipos = alumnos = lee_inventario(fichero)
            self.redes = {ip.rsplit(".", 1)[0] for _, _, ip, _ in equipos}
        else:
            self.aula = {"SMRV": "SMRD"}.get(aula.upper(), aula.upper())
            if self.aula not in AULAS:
                sys.exit(f"[ERR] Aula desconocida: {aula}. Valen SMRD, IABD, ESO o un inventario .ini.")
            self.redes = {AULAS[self.aula]}
            if (fichero := ansible / f"equipos{self.aula}.ini").is_file():
                equipos = lee_inventario(fichero)
            de_alumnos = sorted(f for f in (ansible / "rolesUsuario").glob("*.ini")
                                if f"{self.aula}-alumnos" in f.name)
            if de_alumnos:
                alumnos = lee_inventario(de_alumnos[-1])     # el del último curso
        self.inventario = {}
        for _, nombre, ip, _ in equipos:
            self.inventario.setdefault(ip, nombre)
        self.cuentas = {}
        for _, _, ip, cuenta in alumnos:
            if cuenta and cuenta != "root" and cuenta not in self.cuentas.setdefault(ip, []):
                self.cuentas[ip].append(cuenta)
        self.modulo, self.lista = "", []
        if self.op.modulo:
            grupos = {g.upper(): g for g, *_ in alumnos}
            if self.op.modulo.upper() not in grupos:
                sys.exit(f"[ERR] No hay ningún módulo {self.op.modulo} en {self.aula}. Hay: {', '.join(grupos) or 'ninguno'}.")
            self.modulo = grupos[self.op.modulo.upper()]
            self.lista = sorted({c.split("@")[0] for g, _, _, c in alumnos if g == self.modulo and c})
        self.usuarios = recogida.usuarios_centro(UBUNTU / "utilesUbuntuControl/homeAlumno/EnciendeAlumno.py")
        self.evita = {re.sub(r"^\w+://|:\d+$", "", VAR[p]) for p in ("PROXY_IABD", "PROXY_SMRD")} | {VAR["NAS_IP_RESPALDO"]}

    def prepara_carpeta(self):
        base = self.op.carpeta
        if not base:
            with contextlib.suppress(OSError):
                base = subprocess.run(["xdg-user-dir", "DESKTOP"], capture_output=True, text=True).stdout.strip()
            base = pathlib.Path(base or pathlib.Path.home()) / "Capturas"
        self.base = pathlib.Path(base).expanduser().resolve()
        self.base.mkdir(parents=True, exist_ok=True)

    def abre_carpeta(self):
        """Carpeta de esta sesión: nueva, o la última si no se cerró bien (visor/en-curso) y es reciente."""
        sufijo = f"-{self.aula}" + (f"-{self.modulo}" if self.modulo else "")
        self.empezado, self.edad_previa = time.monotonic(), 0
        for marca in sorted(self.base.glob(f"????????-????{sufijo}/visor/en-curso"), reverse=True)[:1]:
            datos = marca.with_name("datos.js")
            if datos.exists() and 0 <= time.time() - datos.stat().st_mtime < CONTINUA:
                self.carpeta = marca.parents[1]
                self.edad_previa = max(0, time.time() - float(marca.read_text()))
                self.continua = True
                return
        self.continua = False
        self.carpeta = self.base / (time.strftime("%Y%m%d-%H%M") + sufijo)
        (self.carpeta / "visor").mkdir(parents=True, exist_ok=True)
        (self.carpeta / "visor" / "en-curso").write_text(str(time.time()))

    def edad(self):
        """Segundos desde que empezó la sesión: lo anterior que tenga un alumno no es de esta clase."""
        return int(self.edad_previa + time.monotonic() - self.empezado) + 1

    def equipo(self, ip):
        if ip not in self.equipos:
            ya = {f.relative_to(self.carpeta).as_posix()
                  for f in itertools.chain(self.carpeta.glob(f"*/*-{corta(ip)}/[0-9]*/*-*"),
                                           self.carpeta.glob(f"*/*-{corta(ip)}/[0-9]*/mini/*-*"))}
            self.equipos[ip] = Equipo(ip, self.inventario.get(ip, ""), self.cuentas.get(ip, []), ya)
        return self.equipos[ip]

    # ── Búsqueda en la red ───────────────────────────────────────────────────
    async def saluda(self, ip):
        """Primera línea que da el puerto 22; None si no responde."""
        try:
            lector, escritor = await asyncio.wait_for(asyncio.open_connection(ip, 22), 2)
        except (OSError, TimeoutError):
            return ip, None
        try:
            return ip, (await asyncio.wait_for(lector.readline(), 3)).decode("ascii", "replace")
        except (OSError, TimeoutError, ValueError):
            return ip, ""
        finally:
            escritor.close()

    async def recorre(self):
        ips = [ip for red in self.redes for n in range(1, 255) if (ip := f"{red}.{n}") not in self.propias
               and ip not in self.evita and str(n) != VAR["NAS_OCTETO"]
               and not (ip in self.equipos and (self.equipos[ip].reciente() or self.equipos[ip].rechaza))]
        return await asyncio.gather(*map(self.saluda, ips))

    def busca(self):
        while not self.fin.is_set():
            try:
                for ip, saludo in asyncio.run(self.recorre()):
                    tipo = "ubuntu" if saludo and "Ubuntu" in saludo else "windows" if saludo and "Windows" in saludo else None
                    if ip in self.equipos or tipo == "ubuntu":
                        self.equipo(ip).saludo = tipo
            except OSError as error:
                self.anota(f"Búsqueda en la red: {error}")
            self.fin.wait(BUSQUEDA)

    # ── SSH ──────────────────────────────────────────────────────────────────
    def ssh(self, equipo, cuenta, *resto):
        clave = ["-i", self.op.clave, "-o", "IdentitiesOnly=yes"] if self.op.clave else []
        return ["ssh", *clave, "-T", "-a", "-x", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "-o", "ClearAllForwardings=yes",
                "-o", "ControlMaster=auto", "-o", f"ControlPath={self.sockets}/%C", "-o", "ControlPersist=60",
                *resto, "-l", cuenta, equipo.ip]

    def entra(self, equipo, cuenta, programa, argumentos, entrada, usa):
        """Ejecuta <programa> (sh) en el equipo y pasa su salida a usa(proceso). → None o el error de ssh."""
        orden = self.ssh(equipo, cuenta) + [shlex.join(["sh", "-c", programa, "iac", *map(str, argumentos)])]
        # Los errores, a un fichero: la conexión que queda abierta no puede heredar una tubería.
        with tempfile.TemporaryFile() as errores, \
                recogida.conexion(orden, entrada, stderr=errores, start_new_session=True) as proceso:
            if usa(proceso):
                return None
            codigo = proceso.wait()
            errores.seek(0)
            texto = errores.read(2000).decode("utf-8", "replace").strip()
            return None if codigo == 0 else texto or f"ssh terminó con {codigo}"

    def recoge(self, equipo, cuenta, modo):
        """Una visita. → live, activo, parado, ajeno, rechazado o caido."""
        respuesta = []

        def usa(proceso):
            for linea in itertools.islice(iter(lambda: proceso.stdout.readline(1000), b""), 30):
                if linea.startswith(b"IAC|"):     # antes puede hablar el .bashrc del alumno
                    break
            else:
                return False
            campos = (linea.decode("utf-8", "replace").strip().split("|") + [""] * 5)[1:6]
            clase, usuario, estado, detalle, login = campos
            if clase != "live" and not equipo.nombre:
                clase = "ajeno"
            respuesta.append(clase)
            equipo.contacto = time.monotonic()
            equipo.rechaza = False
            equipo.clase = clase if clase in ("live", "ajeno") else "instalado"
            if clase == "live":
                equipo.usuario = usuario if recogida.USUARIO.fullmatch(usuario) else ""
                equipo.estado, equipo.detalle = ("profesor" if estado == "P" else "ok") if equipo.usuario else "libre", ""
            elif clase == "activo":
                equipo.usuario = usuario if recogida.USUARIO.fullmatch(usuario) else ""
                equipo.estado, equipo.detalle, equipo.login = estado, limpia(detalle), login
            elif clase == "parado":
                equipo.usuario, equipo.estado, equipo.detalle = "", "", ""
            if clase != "ajeno":
                self.recolector.guarda(equipo, proceso.stdout)
            return True

        cuantas = 0 if self.sin_sitio else recogida.POR_VUELTA
        error = None
        try:
            error = self.entra(equipo, cuenta, REMOTO, [modo, cuantas, self.edad(), PROFESOR, SIN_PROFESOR],
                               equipo.lista(), usa)
        except (OSError, tarfile.TarError, ValueError):
            pass                     # corte a medias: se sigue en la próxima vuelta
        if respuesta:
            return respuesta[0]
        return "rechazado" if error and re.search(r"Permission denied|authentication failures", error) else "caido"

    def lanza(self, equipo, cuenta):
        login = cuenta.split("@")[0].lower()
        usuarios = "".join(f"{l} {u} {t}\n" for l, (u, _, t) in self.usuarios.items() if cuenta == "root" or l == login)
        paquete = io.BytesIO()
        with tarfile.open(fileobj=paquete, mode="w:gz") as tar:
            for f in (AQUI / "captura-alumno.sh", ISO / "1e-ConvierteWebp.py", ISO / "1e-CapturaPortal.py"):
                tar.add(f, f.name)
            ficha = tarfile.TarInfo("usuarios")
            ficha.size = len(usuarios.encode())
            tar.addfile(ficha, io.BytesIO(usuarios.encode()))
        error = None
        with contextlib.suppress(OSError):
            error = self.entra(equipo, cuenta, LANZA,
                               [PROFESOR, corta(equipo.ip), VAR["CAPTURAS_LOCAL_INTERVALO"], VAR["CAPTURAS_INTERVALO"],
                                SIN_PROFESOR], paquete.getvalue(), lambda proceso: False)
        if error:
            equipo.estado, equipo.detalle = "fallo", limpia(error.splitlines()[-1])
            self.anota(f"{equipo.nombre}: no arranca la captura: {error}")
        else:
            equipo.proximo = time.monotonic() + 3

    def atiende(self, equipo):
        equipo.proximo = time.monotonic() + RECOGIDA
        cuentas = [equipo.cuenta] if equipo.cuenta else ["root", *equipo.alumnos]
        for cuenta in cuentas:
            clase = self.recoge(equipo, cuenta, "sigue")
            if clase == "caido":
                if not equipo.reciente():       # que lo vuelva a encontrar la búsqueda
                    equipo.saludo, equipo.rechaza = None, False
                return
            if clase == "rechazado":
                continue
            equipo.cuenta = cuenta
            if clase == "ajeno":
                equipo.proximo = time.monotonic() + REINTENTO_AJENO
            elif clase == "parado" and not self.fin.is_set():
                self.lanza(equipo, cuenta)
            elif equipo.estado == "otro" and equipo.login and equipo.login not in cuentas:
                cuentas.append(equipo.login)      # sentado hay otro alumno: con su cuenta
                continue
            return
        equipo.cuenta = None
        if equipo.estado != "otro":
            equipo.rechaza = True
            equipo.usuario = ""
        equipo.proximo = time.monotonic() + (REINTENTO if equipo.nombre else REINTENTO_AJENO)

    # ── Cierre ───────────────────────────────────────────────────────────────
    def cierra(self, equipo):
        """→ None si se ha parado (o no hacía falta); si no, el motivo."""
        limite = time.monotonic() + CIERRE
        if equipo.hilo:
            equipo.hilo.join(CIERRE)
        if equipo.clase != "instalado" or not equipo.cuenta:
            return None
        fallos = 0
        while time.monotonic() < limite:
            antes = len(equipo.recibidas)
            clase = self.recoge(equipo, equipo.cuenta, "cierra")
            if clase not in ("activo", "parado"):
                # Al cerrar la sesión gráfica se corta también la conexión abierta: con otra vale.
                fallos += 1
                if fallos == 3:
                    return "no responde"
                time.sleep(1)
                continue
            if len(equipo.recibidas) == antes or self.sin_sitio:
                if clase == "parado":
                    with contextlib.suppress(OSError):
                        self.entra(equipo, equipo.cuenta, REMOTO, ["borra", 0, 0, PROFESOR, 0], equipo.lista(), lambda p: False)
                return None
        return "quedan capturas por traer"

    def termina(self):
        self.escribe("Cerrando: paro la captura en los equipos y traigo lo que falta (otra vez Ctrl+C para salir ya)…")
        equipos = [e for e in list(self.equipos.values()) if e.contacto]
        with ThreadPoolExecutor(max(1, len(equipos))) as hilos:
            for equipo, problema in zip(equipos, hilos.map(self.cierra, equipos)):
                if problema:
                    self.escribe(f"  {equipo.nombre or equipo.ip}: {problema}. Dejará de capturar solo antes de {SIN_PROFESOR // 60} min.")
            for e in equipos:
                hilos.submit(subprocess.run, self.ssh(e, e.cuenta or "root", "-O", "exit"),
                             stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
        self.escribe_datos()
        (self.carpeta / "visor" / "en-curso").unlink(missing_ok=True)
        self.escribe(f"Terminado. Capturas: {self.carpeta / 'index.html'}")

    # ── Pantalla y log ───────────────────────────────────────────────────────
    def anota(self, texto):
        with contextlib.suppress(OSError):
            self.op.log.write(time.strftime("%F %T ") + texto + "\n")
            self.op.log.flush()

    def escribe(self, texto):
        self.anota(texto)
        with contextlib.suppress(OSError):     # la terminal puede estar ya cerrada
            print(texto, flush=True)

    def nombre(self, usuario):
        return self.usuarios.get(usuario.lower(), ("", "", ""))[1]

    def fila(self, e):
        """(prioridad, usuario, nombre, equipo, IP, estado, color, última captura), o None si va en el resumen."""
        prefijo = "ModoRdp" if e.clase == "live" else "Ubuntu"
        vista = self.recolector.vistas.get((e.usuario, prefijo, corta(e.ip)))
        ultima = time.strftime("%H:%M:%S", time.localtime(vista)) if vista else ""
        donde = e.nombre or (f"RDP-{e.usuario}" if e.usuario else "modo RDP")
        if e.clase == "live":
            donde = f"RDP-{e.usuario}" if e.usuario else "modo RDP"
        if e.rechaza:
            return (0, "", "", donde, e.ip, "NO ACCEDE", "r", "") if e.nombre else None
        if e.saludo == "windows":
            return (3, "", "", donde, e.ip, "Windows: todavía no", "t", "")
        if not e.contacto or e.estado in ("profesor", "nadie", "libre") or e.clase == "ajeno":
            return None
        if not e.reciente():
            return (0, e.usuario, self.nombre(e.usuario), donde, e.ip, "APAGADO o sin red", "r", ultima) if e.usuario else None
        texto, color = ESTADOS.get(e.estado, (e.estado, "r"))
        if e.estado == "ok" and time.time() - (vista or 0) > 40:
            texto, color = ("sin capturas nuevas", "r") if vista else ("OK, esperando la primera captura", "a")
        if e.detalle:
            texto += f": {e.detalle}"
        return (0 if color == "r" else 1, e.usuario, self.nombre(e.usuario), donde, e.ip, texto, color, ultima)

    def lineas(self, ancho):
        equipos = sorted(self.equipos.values(), key=lambda e: tuple(map(int, e.ip.split("."))))
        filas = sorted((f for f in map(self.fila, equipos) if f), key=lambda f: (f[0], f[1].lower()))
        capturando = sum(f[5].startswith("OK") for f in filas)
        salida = [f"\x1b[1mSupervisión de {self.aula} {self.modulo}\x1b[0m  ·  {time.strftime('%H:%M:%S')}  ·  {capturando} con captura",
                  f"Visor: {self.carpeta / 'index.html'}", ""]
        if self.sin_sitio:
            salida.insert(2, COLOR["r"] + "DISCO LLENO en este equipo: no se traen más capturas (los alumnos las conservan).\x1b[0m")
        cabecera = ("USUARIO", "NOMBRE", "EQUIPO", "IP", "ESTADO", "ÚLTIMA")
        tabla = [cabecera] + [(f[1], f[2], f[3], f[4], f[5], f[7]) for f in filas]
        anchos = [max(map(len, columna)) for columna in zip(*tabla)]
        anchos[1] = max(6, min(anchos[1], ancho - sum(anchos) + anchos[1] - 12))
        for fila, color in zip(tabla, ["t"] + [f[6] for f in filas]):
            texto = "  ".join(c[:a].ljust(a) for c, a in zip(fila, anchos))[:ancho]
            salida.append(f"{COLOR[color]}{texto}\x1b[0m" if color != "v" else texto)
        if not filas:
            salida.append("Buscando equipos…" if time.monotonic() - self.empezado < 15 else "Todavía no hay ningún alumno.")
        salida.append("")

        def resumen(titulo, elegidos):
            if elegidos:
                salida.append(f"{titulo} ({len(elegidos)}): {', '.join(elegidos)}")
        resumen("Sin sesión", [e.nombre for e in equipos if e.clase == "instalado" and e.estado == "nadie" and e.reciente()])
        resumen("Modo RDP, sin identificar", [e.ip for e in equipos if e.clase == "live" and e.estado == "libre" and e.reciente()])
        resumen("Profesores", [f"{e.usuario} ({e.nombre or e.ip})" for e in equipos if e.estado == "profesor" and e.reciente()])
        resumen("Apagados", [e.nombre for e in equipos if e.nombre and not e.saludo and not e.reciente() and not e.usuario])
        presentes = {e.usuario.lower() for e in equipos if e.reciente()}
        resumen(f"Faltan de {self.modulo}", [u for u in self.lista if u.lower() not in presentes])
        resumen("Otros Ubuntu de la red que no dejan entrar", [e.ip for e in equipos if e.rechaza and not e.nombre])
        if any(f[5].startswith("NO ACCEDE") for f in filas):
            salida += ["", "Para los que dicen NO ACCEDE: que el alumno pegue esto en un terminal de su equipo",
                       f"(echo; wget -qO- {VAR['GITRAW']}/Autorizados.txt | grep ^ssh-) >> ~/.ssh/authorized_keys"]
            salida[-1] = "mkdir -pm 700 ~/.ssh; " + salida[-1] + "; chmod 600 ~/.ssh/authorized_keys"
        return salida + ["", "Ctrl+C para terminar."]

    def pinta(self):
        for e in list(self.equipos.values()):          # los cambios, al log
            fila = self.fila(e)
            dicho = " ".join(filter(None, (fila[1], fila[5]))) if fila else e.estado if e.reciente() else ""
            if dicho != e.dicho:
                e.dicho = dicho
                if dicho:
                    texto = f"{e.nombre or e.ip}: {'sin sesión' if dicho == 'nadie' else dicho}"
                    self.anota(texto) if self.tty else self.escribe(texto)
        if self.tty:
            ancho, alto = shutil.get_terminal_size()
            lineas = self.lineas(ancho)
            if sum(max(1, -(-len(re.sub(r"\x1b\[[0-9;]*m", "", l)) // ancho)) for l in lineas) > alto:
                lineas = lineas[:alto - 1]
            with contextlib.suppress(OSError):
                sys.stdout.write("\x1b[H" + "".join(l + "\x1b[K\n" for l in lineas)[:-1] + "\x1b[J")
                sys.stdout.flush()

    # ── Bucle principal ──────────────────────────────────────────────────────
    def escribe_datos(self):
        try:
            self.recolector.escribe_datos()
        except OSError as error:
            self.anota(f"Lista del visor: {error}")

    def senal(self, *_):
        if self.fin.is_set():
            os._exit(130)
        self.fin.set()

    def corre(self):
        for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(s, self.senal)
        self.tty = sys.stdout.isatty()
        self.escribe(("Continúo" if self.continua else "Empieza") + f" la sesión de {self.aula}. Visor: {self.carpeta / 'index.html'}")
        if self.tty:
            sys.stdout.write("\x1b[?1049h\x1b[?25l")
        threading.Thread(target=self.busca, daemon=True).start()
        escrito = -RECOGIDA
        try:
            while not self.fin.is_set():
                ahora = time.monotonic()
                self.sin_sitio = shutil.disk_usage(self.carpeta).free < recogida.LIBRE_MINIMO
                for e in list(self.equipos.values()):
                    if e.saludo == "ubuntu" and ahora >= e.proximo and not (e.hilo and e.hilo.is_alive()):
                        e.hilo = threading.Thread(target=self.atiende, args=(e,), daemon=True)
                        e.hilo.start()
                if ahora - escrito >= RECOGIDA:
                    escrito = ahora
                    self.escribe_datos()
                self.pinta()
                self.fin.wait(1)
        finally:
            if self.tty:
                with contextlib.suppress(OSError):
                    sys.stdout.write("\x1b[?1049l\x1b[?25h")
                    sys.stdout.flush()
        self.termina()


def limpia(texto):
    """Texto que viene de un alumno: sin nada que pueda tocar la terminal."""
    return "".join(c for c in texto if c.isprintable())[:80]


def avisos_previos(op):
    """Avisa si la clave de este usuario no está en Autorizados.txt."""
    publicas = [pathlib.Path(op.clave + ".pub")] if op.clave else list((pathlib.Path.home() / ".ssh").glob("*.pub"))
    texto = "".join(f.read_text(errors="replace") + "\n" for f in publicas if f.is_file())
    if not op.clave:
        with contextlib.suppress(OSError, subprocess.TimeoutExpired):
            texto += subprocess.run(["ssh-add", "-L"], capture_output=True, text=True, timeout=5).stdout
    mias = set(re.findall(r"^(?:ssh|ecdsa|sk)-\S+ (\S+)", texto, re.MULTILINE))
    with contextlib.suppress(OSError):
        autorizadas = (UBUNTU.parent / "Autorizados.txt").read_text(errors="replace").split()
        if not mias & set(autorizadas):
            print("[!] Ninguna clave SSH de este usuario está en Autorizados.txt: puede que los alumnos no te dejen entrar.", file=sys.stderr)
            time.sleep(3)


def main():
    p = argparse.ArgumentParser(prog="supervision.sh", usage="supervision.sh [AULA|inventario.ini] [MÓDULO] [--clave F] [--carpeta DIR]")
    p.add_argument("aula", nargs="?")
    p.add_argument("modulo", nargs="?")
    p.add_argument("--clave")
    p.add_argument("--carpeta")
    op = p.parse_args()
    dir_log = pathlib.Path.home() / ".local/state/IAC-IESMHP"
    dir_log.mkdir(parents=True, exist_ok=True)
    op.log = open(dir_log / "supervision.log", "a", encoding="utf-8")
    avisos_previos(op)
    Supervision(op).corre()


if __name__ == "__main__":
    main()
