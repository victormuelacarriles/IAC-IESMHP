#!/usr/bin/env python3
# =============================================================================
#  1f-RecogeCapturas.py  —  trae al equipo del profesor las capturas de todos
#
#  Lo lanza 1f-ModoRDPprofesor.sh como el usuario del Live. Cada <intervalo> s
#  entra por SSH, a la vez, en todos los alumnos que han consultado la clave y se
#  trae las capturas nuevas a <destino>, con el mismo esquema que la cabina:
#    <usuario>/ModoRdp-<IP2>/<aaaammdd>/ModoRdp-<usuario>-<IP2>-<fecha>-<hora>.webp
#  Cada equipo tiene su hilo y un tiempo límite: uno apagado o lento no frena al
#  resto. Lo que no dé tiempo a traer llega en la vuelta siguiente.
#
#  También mantiene <ssh_config>, para poder hacer «ssh SMRV30».
#
#  El contenido viene de equipos de alumnos: solo se aceptan ficheros normales con
#  el nombre y el tamaño esperados; lo demás se descarta.
#
#  Todo está en memoria (Live). Si queda poco sitio se borran las más antiguas de
#  ESTE equipo; los alumnos conservan las suyas y la cabina también.
#
#  Uso: python3 -I 1f-RecogeCapturas.py <dir_alumnos> <clave> <destino>
#                                       <ssh_config> <intervalo> <dir_remoto>
#  Lo que imprime son avisos para el profesor.
# =============================================================================
import os
import pathlib
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import threading
import time

dir_alumnos, clave, destino, ssh_config = map(pathlib.Path, sys.argv[1:5])
INTERVALO = int(sys.argv[5])
DIR_REMOTO = sys.argv[6]

LIMITE = 20               # segundos por alumno y vuelta
POR_VUELTA = 60           # capturas por alumno y vuelta: el atraso se recupera poco a poco
TAM_MAXIMO = 10 * 2**20   # bytes por captura
LIBRE_MINIMO = 500 * 2**20
SIN_NOTICIAS = 60         # segundos sin saber de un alumno para avisar
USUARIO = re.compile(r"[A-Za-z0-9._-]{1,64}")
CAPTURA = re.compile(r"ModoRdp-[0-9.]{3,7}/[0-9]{8}/ModoRdp-[A-Za-z0-9._-]{1,90}\.(webp|png)")

# Cabecera de 64 caracteres con el usuario y, detrás, un tar con lo nuevo.
REMOTO = """
export LC_ALL=C
printf '%-64.64s' "$(sed -n 's/^usuario=//p' /run/iac-modordp/sesion)"
u="$(sed -n 's/^usuario=//p' /run/iac-modordp/sesion)"
cd {dir}/"$u" 2>/dev/null || exit 0
find . -type f -name 'ModoRdp-*' -printf '%T@ %P\\n' | sort -n | awk -v d={desde} '$1 > d' \
  | head -n {cuantas} | cut -d' ' -f2- | tar --format=pax -cf - -T -
"""


class Alumno:
    def __init__(self, ip):
        self.ip = ip
        self.usuario = None
        self.ultima = "0"        # hora (del alumno) de la última captura traída
        self.contacto = 0.0
        self.avisado = False     # ya se ha dicho que no responde
        self.hilo = None


alumnos = {}
cerrojo = threading.Lock()


def avisa(texto):
    print(texto, flush=True)


def recoge(alumno):
    remoto = REMOTO.format(dir=shlex.quote(DIR_REMOTO), desde=alumno.ultima, cuantas=POR_VUELTA)
    proceso = subprocess.Popen(
        ["ssh", "-F", "none", "-i", str(clave), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
         "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
         "-o", "LogLevel=ERROR", f"root@{alumno.ip}", remoto],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    reloj = threading.Timer(LIMITE, proceso.kill)
    reloj.start()
    try:
        usuario = proceso.stdout.read(64).decode("ascii", "replace").strip()
        if not USUARIO.fullmatch(usuario) or usuario in (".", ".."):
            return
        alumno.contacto = time.monotonic()
        if usuario != alumno.usuario or alumno.avisado:
            avisa(f"Alumno conectado: {usuario} ({alumno.ip})")
            alumno.usuario, alumno.avisado = usuario, False
            escribe_ssh_config()
        guarda(alumno, proceso.stdout)
    except (OSError, tarfile.TarError):
        pass                     # corte a medias: se sigue en la próxima vuelta
    finally:
        reloj.cancel()
        proceso.kill()
        proceso.wait()


def guarda(alumno, flujo):
    base = destino / alumno.usuario
    with tarfile.open(fileobj=flujo, mode="r|") as tar:
        for miembro in tar:
            if not (miembro.isreg() and CAPTURA.fullmatch(miembro.name) and miembro.size <= TAM_MAXIMO):
                continue
            fichero = base / miembro.name
            fichero.parent.mkdir(parents=True, exist_ok=True)
            parcial = fichero.with_name("." + fichero.name)
            with open(parcial, "wb") as salida:
                shutil.copyfileobj(tar.extractfile(miembro), salida)
            hora = float(miembro.pax_headers.get("mtime", miembro.mtime))
            os.utime(parcial, (hora, hora))
            parcial.rename(fichero)
            alumno.ultima = repr(hora)


def escribe_ssh_config():
    with cerrojo:
        texto = "# Lo escribe 1f-RecogeCapturas.py: alumnos detectados.\n"
        for a in sorted((a for a in list(alumnos.values()) if a.usuario), key=lambda a: a.contacto, reverse=True):
            texto += (f"Host {a.usuario} {a.usuario.lower()} RDP-{a.usuario} {a.ip}\n"
                      f"    HostName {a.ip}\n    User root\n    IdentityFile {clave}\n"
                      "    IdentitiesOnly yes\n    StrictHostKeyChecking no\n"
                      "    UserKnownHostsFile /dev/null\n    LogLevel ERROR\n")
        parcial = ssh_config.with_name(ssh_config.name + ".tmp")
        parcial.write_text(texto)
        parcial.rename(ssh_config)


aviso_espacio = False


def haz_sitio():
    """Borra las capturas más antiguas de este equipo si queda poca memoria."""
    global aviso_espacio
    if shutil.disk_usage(destino).free >= LIBRE_MINIMO:
        return
    ficheros = sorted(destino.glob("*/ModoRdp-*/*/ModoRdp-*"), key=lambda f: f.stat().st_mtime)
    for f in ficheros[:max(1, len(ficheros) // 10)]:
        f.unlink(missing_ok=True)
    if not aviso_espacio:
        aviso_espacio = True
        avisa("AVISO: queda poca memoria. Se van borrando las capturas más antiguas de este equipo.")


destino.mkdir(parents=True, exist_ok=True)
escribe_ssh_config()
while True:
    inicio = time.monotonic()
    for marca in dir_alumnos.iterdir():
        alumnos.setdefault(marca.name, Alumno(marca.name))
    for a in alumnos.values():
        if a.hilo is None or not a.hilo.is_alive():
            a.hilo = threading.Thread(target=recoge, args=(a,), daemon=True)
            a.hilo.start()
        if a.usuario and not a.avisado and inicio - a.contacto > SIN_NOTICIAS:
            a.avisado = True
            avisa(f"AVISO: {a.usuario} ({a.ip}) no responde.")
    haz_sitio()
    time.sleep(max(1.0, INTERVALO - (time.monotonic() - inicio)))
