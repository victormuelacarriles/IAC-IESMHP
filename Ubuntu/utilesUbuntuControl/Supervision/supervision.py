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
#
#  En un equipo puede haber varias personas (una sentada y otras por RDP). El del profesor
#  se trata como los demás; a quien lanza esto no se le captura en él.
#
#  La sesión RDP que un alumno abre desde un Live en modo RDP no se captura: ya se ve en la
#  pantalla del Live. A cada equipo se le dicen las IP de los Live que se están capturando.
#
#  El visor se sirve en http://127.0.0.1 (clase Web) para poder mandar mensajes desde él: una
#  página abierta como fichero no puede. Solo atiende a este usuario, porque en este equipo
#  puede haber alumnos por RDP. En el del alumno los muestra mensaje-alumno.py.
# =============================================================================
import argparse
import asyncio
import contextlib
import fcntl
import http.server
import importlib.util
import io
import itertools
import json
import os
import pathlib
import re
import secrets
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
import typing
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

MAX_SESIONES = 100        # personas por equipo que se aceptan
MAX_MENSAJE = 300         # caracteres; GNOME enseña unas 6 líneas. El mismo límite que en 1f-Visor.html

# Lo que se ejecuta en cada equipo. Responde «IAC|clase», una línea por persona
# «usuario|estado|detalle|login|sitio», «IAC|fin» y el tar con las capturas que faltan aquí. Antes de
# las personas, «IAC|mensaje|<id>.leido» (o .fallo) por cada mensaje de $pendientes ya resuelto. $modo:
#   sigue   da señales de vida al agente        cierra  lo para, si no hay otro profesor
#   borra   borra de ese equipo lo ya traído (solo si el agente está parado)
SITIO = f"""
export LC_ALL=C
if [ "$(id -u)" = 0 ]; then R=/run; B={shlex.quote(CAPTURAS_ALUMNO)}; U=
else R="${{XDG_RUNTIME_DIR:-/run/user/$(id -u)}}"; B="$HOME/.local/state/iac-capturas"; U=--user; fi
D="$R/iac-supervision"; M="$R/iac-mensajes"
vivo() {{ echo "$lives" > "$D/.$profe" && mv -f "$D/.$profe" "$D/profes/$profe"; }}
"""
REMOTO = recogida.MANDA + SITIO + r"""
modo="$1"; cuantas="$2"; edad="$3"; profe="$4"; sin_profesor="$5"; pendientes="$6"; lives="$7"
exec 3<&0
mensajes() { for i in $pendientes; do for f in "$i.leido" "$i.fallo"; do [ ! -e "$M/$f" ] || echo "IAC|mensaje|$f"; done; done; }
if [ -d /run/iac-modordp ]; then
    f=/run/iac-modordp/sesion
    u="$(sed -n 's/^usuario=//p' $f 2>/dev/null | head -n1)"
    grep -qx tipo=P $f 2>/dev/null && e=profesor || e=ok
    echo 'IAC|live'; mensajes
    printf '%s|%s|||\nIAC|fin\n' "$u" "$e"
    [ -n "$u" ] && [ $e = ok ] && cd "$B" 2>/dev/null && manda "$cuantas" -path "./$u/*"
    exit 0
fi
activo() { systemctl $U is-active -q iac-supervision 2>/dev/null; }
if [ "$modo" = cierra ]; then
    rm -f "$D/profes/$profe"
    [ -n "$(find "$D/profes" -type f -newermt "-$sin_profesor seconds" 2>/dev/null)" ] \
        || systemctl $U stop iac-supervision 2>/dev/null
elif [ "$modo" = borra ]; then
    activo || { cd "$B" 2>/dev/null && gzip -dc <&3 | tr '\n' '\0' | xargs -0r rm -f -- \
        && find . -type f -name sin_cambios.txt | while read -r f; do
               [ -n "$(find "${f%/*}" -type f -name 'Ubuntu-*' | head -n1)" ] || rm -f -- "$f"
           done; find . -mindepth 1 -type d -empty -delete; }
    exit 0
fi
if activo; then
    [ "$modo" = cierra ] || vivo
    echo 'IAC|activo'; mensajes
    printf '%s\nIAC|fin\n' "$(cat "$D/estado" 2>/dev/null || echo '||||')"
else
    echo 'IAC|parado'; mensajes
    printf '||||\nIAC|fin\n'
fi
cd "$B" 2>/dev/null && manda "$cuantas" -newermt "@$(( $(date +%s) - edad ))"
"""
# Recibe por la entrada un tar.gz con el agente y lo arranca.
LANZA = SITIO + r"""
profe="$1"; ip2="$2"; intervalo="$3"; destello="$4"; sin_profesor="$5"; lives="$6"
umask 022
mkdir -p "$D" && tar -xzf - -C "$D" --no-same-owner && chmod 600 "$D/usuarios" || exit 1
mkdir -pm 700 "$D/profes" && vivo || exit 1
exec systemd-run $U --quiet --collect --unit=iac-supervision -p Nice=10 -p TimeoutStopSec=15 \
    bash "$D/captura-alumno.sh" "$ip2" "$B" "$intervalo" "$destello" "$sin_profesor"
"""
# Recibe por la entrada un tar.gz con mensaje-alumno.py y el texto, y lo arranca.
ENVIA = SITIO + r"""
id="$1"; login="$2"
umask 077
mkdir -p "$M/$id" && tar -xzf - -C "$M/$id" --no-same-owner || exit 1
exec systemd-run $U --quiet --collect --unit="iac-mensaje-$id" -p RuntimeMaxSec=4h \
    python3 -I "$M/$id/mensaje-alumno.py" "$login"
"""

# estado que manda el agente → (texto, color)
ESTADOS = {"ok": ("OK", "v"), "destello": ("OK, con destello", "a"), "bloqueada": ("pantalla bloqueada", "a"),
           "texto": ("en consola de texto: no se captura", "r"), "fallo": ("NO SE CAPTURA", "r"),
           "otro": ("NO ACCEDE a su cuenta", "r"), "": ("arrancando la captura…", "a")}
APARTE = {"profesor": "profesor", "nadie": "sin sesión", "libre": "sin identificar",      # no van en la tabla
          "modordp": "no se captura: ya se ve en su modo RDP"}
SIN_MENSAJES = {*APARTE, "otro", "texto"}    # estados en los que no se le puede mandar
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


def empaqueta(ficheros, textos):
    """tar.gz con <ficheros> (rutas) y <textos> (nombre → contenido)."""
    paquete = io.BytesIO()
    with tarfile.open(fileobj=paquete, mode="w:gz") as tar:
        for f in ficheros:
            tar.add(f, f.name)
        for nombre, texto in textos.items():
            ficha = tarfile.TarInfo(nombre)
            ficha.size = len(texto.encode())
            tar.addfile(ficha, io.BytesIO(texto.encode()))
    return paquete.getvalue()


class Sesion(typing.NamedTuple):
    """Una persona en un equipo. Sin usuario: lo que se sabe del equipo cuando no hay nadie."""
    usuario: str = ""
    estado: str = ""
    detalle: str = ""
    login: str = ""
    sitio: str = ""       # local o RDP; vacío en un Live


def lee_sesion(linea, clase):
    usuario, estado, detalle, login, sitio = (linea.decode("utf-8", "replace").strip().split("|") + [""] * 5)[:5]
    if not recogida.USUARIO.fullmatch(usuario):
        usuario = ""
    if clase == "live" and not usuario:
        estado = "libre"
    return Sesion(usuario, limpia(estado), limpia(detalle), limpia(login), limpia(sitio))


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
        self.sesiones = []
        self.dicho = {}             # usuario → lo último que se ha anotado de él

    def reciente(self):
        return bool(self.contacto) and time.monotonic() - self.contacto < recogida.SIN_NOTICIAS

    def estados(self):
        return {s.estado for s in self.sesiones}

    def clave(self, s):
        """La de Recolector.vistas y, unida con «|», la del visor."""
        return s.usuario, "ModoRdp" if self.clase == "live" else "Ubuntu", corta(self.ip)


class Mensaje:
    """El último mandado a un alumno."""

    def __init__(self, texto, equipo):
        self.id = secrets.token_hex(8)
        self.texto, self.equipo = texto, equipo
        self.pon("enviando")

    def pon(self, estado, detalle=""):
        """enviando, enviado, leido o fallo."""
        self.visto = {"e": estado, "d": detalle, "t": round(time.time()), "x": self.texto}


class Supervision:
    def __init__(self, op):
        self.op = op
        self.fin = threading.Event()
        self.equipos = {}
        self.mensajes = {}          # clave del visor → Mensaje
        self.web = None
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
        ips = [ip for red in self.redes for n in range(1, 255)
               if ((ip := f"{red}.{n}") not in self.evita or ip in self.propias) and str(n) != VAR["NAS_OCTETO"]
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
        pendientes = {m.id: (clave, m) for clave, m in list(self.mensajes.items())
                      if m.equipo is equipo and m.visto["e"] == "enviado"}

        def resuelve(cual, resultado):
            clave, m = pendientes.get(cual, ("", None))
            if m and resultado == "leido":
                m.pon("leido")
            elif m:
                m.pon("fallo", "no se ha podido mostrar, o ha cerrado la sesión sin leerlo")
            if m:
                self.anota(f"Mensaje a {clave}: {m.visto['e']}")

        def usa(proceso):
            lineas = iter(lambda: proceso.stdout.readline(1000), b"")
            for linea in itertools.islice(lineas, 30):
                if linea.startswith(b"IAC|"):     # antes puede hablar el .bashrc del alumno
                    break
            else:
                return False
            clase, sesiones = linea.decode("utf-8", "replace").strip().split("|")[1], []
            for linea in itertools.islice(lineas, MAX_SESIONES + len(pendientes) + 1):
                if linea.startswith(b"IAC|fin"):
                    break
                if linea.startswith(b"IAC|mensaje|"):
                    resuelve(*linea.decode("ascii", "replace").strip().split("|")[2].partition(".")[::2])
                    continue
                sesiones.append(lee_sesion(linea, clase))
            else:
                return False
            if clase != "live" and not equipo.nombre:
                clase = "ajeno"
            respuesta.append(clase)
            equipo.contacto = time.monotonic()
            equipo.rechaza = False
            equipo.clase = clase if clase in ("live", "ajeno") else "instalado"
            equipo.sesiones = [] if clase == "ajeno" else sesiones
            if clase != "ajeno":
                self.recolector.guarda(equipo, proceso.stdout)
            return True

        cuantas = 0 if self.sin_sitio else recogida.POR_VUELTA
        error = None
        try:
            error = self.entra(equipo, cuenta, REMOTO, [modo, cuantas, self.edad(), PROFESOR, SIN_PROFESOR, " ".join(pendientes),
                                                         self.en_modordp()],
                               equipo.lista(), usa)
        except (OSError, tarfile.TarError, ValueError):
            pass                     # corte a medias: se sigue en la próxima vuelta
        if respuesta:
            return respuesta[0]
        return "rechazado" if error and re.search(r"Permission denied|authentication failures", error) else "caido"

    def en_modordp(self):
        """IP de los Live de alumnos de los que están llegando capturas."""
        return " ".join(e.ip for e in list(self.equipos.values()) if e.clase == "live" and e.reciente() and any(
            s.estado == "ok" and (self.sin_sitio or time.time() - self.recolector.vistas.get(e.clave(s), 0)
                                  < recogida.SIN_NOTICIAS) for s in e.sesiones))

    def lanza(self, equipo, cuenta):
        login = cuenta.split("@")[0].lower()
        usuarios = "".join(f"{l} {u} {t}\n" for l, (u, _, t) in self.usuarios.items() if cuenta == "root" or l == login)
        if equipo.ip in self.propias:     # la primera línea manda: aquí, quien supervisa es profesor
            yo = VAR.get("USER", "").split("@")[0].lower()
            usuarios = f"{yo} {self.usuarios.get(yo, (yo,))[0]} P\n" * bool(yo) + usuarios
        paquete = empaqueta((AQUI / "captura-alumno.sh", ISO / "1e-ConvierteWebp.py", ISO / "1e-CapturaPortal.py"),
                            {"usuarios": usuarios})
        error = None
        with contextlib.suppress(OSError):
            error = self.entra(equipo, cuenta, LANZA,
                               [PROFESOR, corta(equipo.ip), VAR["CAPTURAS_LOCAL_INTERVALO"], VAR["CAPTURAS_INTERVALO"],
                                SIN_PROFESOR, self.en_modordp()], paquete, lambda proceso: False)
        if error:
            equipo.sesiones = [Sesion(estado="fallo", detalle=limpia(error.splitlines()[-1]))]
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
            elif "otro" in equipo.estados() and equipo.estados() <= {"otro", "profesor"}:
                # Solo hay otros alumnos: con la cuenta de uno de ellos.
                otras = [s.login for s in equipo.sesiones if s.estado == "otro" and s.login and s.login not in cuentas]
                if otras:
                    cuentas += otras
                    continue
            return
        equipo.cuenta = None
        if "otro" not in equipo.estados():
            equipo.rechaza = True
            equipo.sesiones = []
        equipo.proximo = time.monotonic() + (REINTENTO if equipo.nombre else REINTENTO_AJENO)

    # ── Mensajes ─────────────────────────────────────────────────────────────
    def destinos(self):
        """A quién se le puede mandar un mensaje ahora: clave del visor → (equipo, sesión)."""
        return {"|".join(e.clave(s)): (e, s) for e in list(self.equipos.values()) if e.reciente() and e.cuenta
                for s in e.sesiones if s.usuario and s.estado not in SIN_MENSAJES}

    def manda(self, texto, claves):
        destinos = self.destinos()
        self.anota(f"Mensaje a {', '.join(claves)}: {texto}")
        for clave in claves:
            equipo, sesion = destinos.get(clave, (None, None))
            mensaje = self.mensajes[clave] = Mensaje(texto, equipo)
            if equipo:
                threading.Thread(target=self.entrega, args=(clave, mensaje, sesion), daemon=True).start()
            else:
                mensaje.pon("fallo", "no está conectado")

    def entrega(self, clave, mensaje, sesion):
        equipo = mensaje.equipo
        try:
            error = self.entra(equipo, equipo.cuenta or "root", ENVIA, [mensaje.id, sesion.login],
                               empaqueta([AQUI / "mensaje-alumno.py"], {"texto": mensaje.texto}), lambda proceso: False)
        except OSError as fallo:
            error = str(fallo)
        if error:
            mensaje.pon("fallo", limpia(error.splitlines()[-1]))
            self.anota(f"Mensaje a {clave}: no entregado: {error}")
        else:
            mensaje.pon("enviado")

    def sobre_mensajes(self):
        """Lo que pregunta el visor cada pocos segundos."""
        return {"conectados": [] if self.fin.is_set() else list(self.destinos()),
                "estados": {clave: m.visto for clave, m in list(self.mensajes.items())}}

    def abre_web(self):
        for puerto in (int(VAR["SUPERVISION_PUERTO_VISOR"]), 0):
            try:
                self.web = ServidorWeb(self, puerto)
            except OSError as error:
                self.anota(f"Visor en el puerto {puerto}: {error}")
                continue
            threading.Thread(target=self.web.serve_forever, daemon=True).start()
            return

    def visor(self):
        return f"http://{self.web.direccion}/" if self.web else str(self.carpeta / "index.html")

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
                        self.entra(equipo, equipo.cuenta, REMOTO, ["borra", 0, 0, PROFESOR, 0, "", ""], equipo.lista(), lambda p: False)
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

    def filas(self, e):
        """[(prioridad, usuario, nombre, equipo, IP, estado, color, última captura)], sin lo que va en el resumen."""
        donde = e.nombre or "modo RDP"
        if e.rechaza:
            return [(0, "", "", donde, e.ip, "NO ACCEDE", "r", "")] if e.nombre else []
        if e.saludo == "windows":
            return [(3, "", "", donde, e.ip, "Windows: todavía no", "t", "")]
        if not e.contacto:
            return []
        return [self.fila(e, s) for s in e.sesiones
                if s.estado not in APARTE and (s.usuario or e.reciente())]

    def fila(self, e, s):
        vista = self.recolector.vistas.get(e.clave(s))
        ultima = time.strftime("%H:%M:%S", time.localtime(vista)) if vista else ""
        donde = f"RDP-{s.usuario}" if e.clase == "live" else e.nombre + (" (RDP)" if s.sitio == "RDP" else "")
        if not e.reciente():
            return (0, s.usuario, self.nombre(s.usuario), donde, e.ip, "APAGADO o sin red", "r", ultima)
        texto, color = ESTADOS.get(s.estado, (s.estado, "r"))
        if s.estado == "ok" and time.time() - (vista or 0) > 40:
            texto, color = ("sin capturas nuevas", "r") if vista else ("OK, esperando la primera captura", "a")
        if s.detalle:
            texto += f": {s.detalle}"
        return (0 if color == "r" else 1, s.usuario, self.nombre(s.usuario), donde, e.ip, texto, color, ultima)

    def lineas(self, ancho):
        equipos = sorted(self.equipos.values(), key=lambda e: tuple(map(int, e.ip.split("."))))
        filas = sorted(itertools.chain.from_iterable(map(self.filas, equipos)), key=lambda f: (f[0], f[1].lower()))
        capturando = sum(f[5].startswith("OK") for f in filas)
        salida = [f"\x1b[1mSupervisión de {self.aula} {self.modulo}\x1b[0m  ·  {time.strftime('%H:%M:%S')}  ·  {capturando} con captura",
                  f"Visor: {self.visor()}   (Ctrl+clic para abrirlo)" if self.web else f"Visor: {self.visor()}",
                  f"Capturas: {self.carpeta}", ""]
        if self.sin_sitio:
            salida.insert(3, COLOR["r"] + "DISCO LLENO en este equipo: no se traen más capturas (los alumnos las conservan).\x1b[0m")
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
        resumen("Sin sesión", [e.nombre for e in equipos if e.clase == "instalado" and "nadie" in e.estados() and e.reciente()])
        resumen("Modo RDP, sin identificar", [e.ip for e in equipos if e.clase == "live" and "libre" in e.estados() and e.reciente()])
        resumen("Ya se ven en su modo RDP", [f"{s.usuario} ({e.nombre})" for e in equipos if e.reciente()
                                             for s in e.sesiones if s.estado == "modordp"])
        resumen("Profesores", [f"{s.usuario} ({e.nombre or e.ip})" for e in equipos if e.reciente()
                               for s in e.sesiones if s.estado == "profesor"])
        resumen("Apagados", [e.nombre for e in equipos if e.nombre and not e.saludo and not e.reciente()
                             and not any(s.usuario for s in e.sesiones)])
        presentes = {s.usuario.lower() for e in equipos if e.reciente() for s in e.sesiones}
        resumen(f"Faltan de {self.modulo}", [u for u in self.lista if u.lower() not in presentes])
        resumen("Otros Ubuntu de la red que no dejan entrar", [e.ip for e in equipos if e.rechaza and not e.nombre])
        if any(f[5].startswith("NO ACCEDE") for f in filas):
            salida += ["", "Para los que dicen NO ACCEDE: que el alumno pegue esto en un terminal de su equipo",
                       f"(echo; wget -qO- {VAR['GITRAW']}/Autorizados.txt | grep ^ssh-) >> ~/.ssh/authorized_keys"]
            salida[-1] = "mkdir -pm 700 ~/.ssh; " + salida[-1] + "; chmod 600 ~/.ssh/authorized_keys"
        return salida + ["", "Ctrl+C para terminar."]

    def pinta(self):
        for e in list(self.equipos.values()):          # los cambios, al log
            dicho = {f[1]: f[5] for f in self.filas(e)}
            if e.reciente():
                dicho |= {s.usuario: APARTE[s.estado] for s in e.sesiones if s.estado in APARTE}
                dicho |= {u: "ya no está" for u in e.dicho if u and u not in dicho and not e.rechaza}
            for usuario, texto in dicho.items():
                if e.dicho.get(usuario) != texto:
                    texto = f"{e.nombre or e.ip}: {usuario} {texto}".replace(":  ", ": ")
                    self.anota(texto) if self.tty else self.escribe(texto)
            e.dicho = dicho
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
        # Lo que se capturara de ellos antes de conocer su Live sale solo en la copia final.
        self.recolector.ocultas = set() if self.fin.is_set() else {
            e.clave(s) for e in list(self.equipos.values()) for s in e.sesiones if s.estado == "modordp"}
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
        self.abre_web()
        self.escribe(("Continúo" if self.continua else "Empieza") + f" la sesión de {self.aula}. Visor: {self.visor()}")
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


class ServidorWeb(http.server.ThreadingHTTPServer):
    def __init__(self, supervision, puerto):
        self.supervision = supervision
        super().__init__(("127.0.0.1", puerto), Web)
        self.direccion = f"127.0.0.1:{self.server_port}"

    def verify_request(self, peticion, cliente):
        """Solo conexiones de este mismo usuario: el núcleo dice de quién es cada una."""
        origen, destino = f"0100007F:{cliente[1]:04X}", f"0100007F:{self.server_port:04X}"
        for tabla in ("/proc/net/tcp", "/proc/net/tcp6"):
            with contextlib.suppress(OSError):
                for linea in pathlib.Path(tabla).read_text().splitlines()[1:]:
                    campos = linea.split()
                    if campos[1].endswith(origen) and campos[2].endswith(destino):
                        return campos[7] == str(os.getuid())
        return False

    def handle_error(self, peticion, cliente):
        pass                         # el navegador ha cortado: no ensuciar la pantalla


class Web(http.server.SimpleHTTPRequestHandler):
    """La carpeta de la sesión y, en /mensajes y /mensaje, los mensajes a los alumnos."""
    timeout = 30
    path = ""                        # si la petición viene mal, no llega a tener
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map,
                      ".webp": "image/webp", ".js": "text/javascript"}

    def __init__(self, peticion, cliente, servidor):
        super().__init__(peticion, cliente, servidor, directory=str(servidor.supervision.carpeta))

    def ajena(self):
        """Rechaza lo que pida otra página web abierta en el navegador del profesor."""
        aqui = self.server.direccion
        if (self.headers.get("Host") == aqui and self.headers.get("Origin", f"http://{aqui}") == f"http://{aqui}"
                and self.headers.get("Sec-Fetch-Site", "none") in ("none", "same-origin")):
            return False
        self.send_error(403)
        return True

    def send_head(self):             # GET y HEAD de un fichero
        return None if self.ajena() else super().send_head()

    def do_GET(self):
        if self.path != "/mensajes":
            super().do_GET()
        elif not self.ajena():
            self.responde()

    def do_POST(self):
        if self.ajena():
            return
        largo = self.headers.get("Content-Length", "")
        if self.path != "/mensaje" or self.headers.get_content_type() != "application/json" \
                or not largo.isdecimal() or int(largo) > 65536:
            self.send_error(400)
            return
        try:
            datos = json.loads(self.rfile.read(int(largo)))
            texto = limpia(" ".join(datos["texto"].split()), MAX_MENSAJE)
            claves = list(dict.fromkeys(limpia(c) for c in datos["para"]))
        except (ValueError, TypeError, KeyError, AttributeError):
            texto = claves = None
        if not texto or not claves or self.server.supervision.fin.is_set():
            self.send_error(400)
            return
        self.server.supervision.manda(texto, claves)
        self.responde()

    def responde(self):
        cuerpo = json.dumps(self.server.supervision.sobre_mensajes()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def end_headers(self):
        if not self.path.endswith((".webp", ".png")):     # una captura no cambia; lo demás, sí
            self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def list_directory(self, ruta):
        self.send_error(404)

    def log_message(self, *_):
        pass


def limpia(texto, largo=80):
    """Texto que viene de un alumno: sin nada que pueda tocar la terminal."""
    return "".join(c for c in texto if c.isprintable())[:largo]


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
