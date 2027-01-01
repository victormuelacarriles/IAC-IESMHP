#!/usr/bin/env python3
# =============================================================================
#  1f-RecogeCapturas.py  —  trae al equipo del profesor las capturas de todos
#
#  Lo lanza 1f-ModoRDPprofesor.sh como el usuario del Live. Cada <intervalo> s
#  entra por SSH, a la vez, en todos los alumnos que han consultado la clave y se
#  trae las capturas nuevas a <destino>, con el mismo esquema que la cabina:
#    <usuario>/ModoRdp-<IP2>/<aaaammdd>/ModoRdp-<usuario>-<IP2>-<fecha>-<hora>.webp
#  y, en la subcarpeta «mini», una miniatura de cada una.
#  Cada equipo tiene su hilo y un tiempo límite: uno apagado o lento no frena al
#  resto. Lo que no dé tiempo a traer llega en la vuelta siguiente.
#
#  Se pide todo lo que tiene el alumno y falta aquí, de lo más nuevo a lo más
#  antiguo. Si este equipo se apaga y vuelve a arrancar, se ve enseguida la última
#  captura y las anteriores van llegando detrás.
#
#  También mantiene <ssh_config>, para poder hacer «ssh SMRV30», y la lista de
#  capturas del visor (<destino>/visor/datos.js; el formato, en 1f-Visor.html).
#
#  El contenido viene de equipos de alumnos: solo se aceptan ficheros normales con
#  el nombre y el tamaño esperados; lo demás se descarta.
#
#  Los alumnos no guardan capturas repetidas. Con cada tanda llega también, siempre,
#  «sin_cambios.txt» de cada carpeta de capturas: los ratos en que la pantalla siguió igual
#  (líneas «desde hasta», hhmmss). Que avance cuenta como señal de vida.
#
#  Todo está en memoria (Live). Si queda poco sitio se borran las más antiguas de
#  ESTE equipo; los alumnos conservan las suyas y la cabina también.
#
#  Uso: python3 -I 1f-RecogeCapturas.py <dir_alumnos> <clave> <destino>
#                                       <ssh_config> <intervalo> <dir_remoto> <nombres>
#  <nombres>: EnciendeAlumno.py, de donde sale el nombre real de cada usuario.
#  Lo que imprime son avisos para el profesor.
#
#  También es el módulo de utilesUbuntuControl/Supervision/supervision.py (profesor en
#  un Ubuntu instalado), que usa todo lo que hay antes de «Profesor en el Live». Las
#  capturas de un Ubuntu instalado se llaman Ubuntu-… en lugar de ModoRdp-….
# =============================================================================
import contextlib
import gzip
import json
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

LIMITE = 20               # segundos por alumno y vuelta
POR_VUELTA = 120          # ficheros por alumno y vuelta (captura + miniatura): el atraso se recupera poco a poco
TAM_MAXIMO = 10 * 2**20   # bytes por captura
LIBRE_MINIMO = 500 * 2**20
SIN_NOTICIAS = 60         # segundos sin saber de un alumno para avisar
USUARIO = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,63}")
CAPTURA = re.compile(rf"({USUARIO.pattern})/(ModoRdp|Ubuntu)-([0-9.]{{3,7}})/([0-9]{{8}})/(?:mini/)?"
                     r"\2-\1-\3-\4-[0-9]{6}\.(?:webp|png)")
SIN_CAMBIOS = re.compile(rf"({USUARIO.pattern})/(ModoRdp|Ubuntu)-([0-9.]{{3,7}})/[0-9]{{8}}/sin_cambios\.txt")
RATO = re.compile(r"^([01][0-9]|2[0-3])([0-5][0-9])([0-5][0-9]) ([01][0-9]|2[0-3])([0-5][0-9])([0-5][0-9])$", re.MULTILINE)
NOMBRE_CAPTURA = re.compile(r"(?:ModoRdp|Ubuntu)-.*-[0-9]{8}-([0-9]{2})([0-9]{2})([0-9]{2})\.(webp|png)")

# Función de shell para el equipo del alumno: manda un tar con lo que falta de la
# carpeta actual, lo nuevo primero. $1: cuántos ficheros como mucho; el resto,
# condiciones de find. Por el descriptor 3 recibe comprimida la lista de lo que ya
# tiene el profesor. Se compara por nombre y no por hora: el reloj puede cambiar.
MANDA = r"""
manda() {
    cuantas="$1"; shift
    { find . -type f -name sin_cambios.txt "$@" -printf '%P\n'
      find . -type f \( -name 'ModoRdp-*' -o -name 'Ubuntu-*' \) "$@" -printf '%T@ %P\n' \
      | sort -rn | cut -d' ' -f2- \
      | awk 'BEGIN { while (("gzip -dc <&3" | getline f) > 0) ya[f] } !($0 in ya)' \
      | head -n "$cuantas"; } | tar --format=pax -cf - --verbatim-files-from -T -
}
"""


class Origen:
    """Un equipo del que se traen capturas."""

    def __init__(self, ip, recibidas=()):
        self.ip = ip
        self.usuario = None
        self.recibidas = set(recibidas)   # ficheros ya traídos (aunque luego se borren por falta de sitio)
        self.ultima = {}         # como Recolector.vistas → hora (del alumno) de su fichero más nuevo de la última vuelta
        self.quietas = {}        # «sin_cambios.txt» → su hora (del alumno) en la última vuelta
        self.contacto = 0.0
        self.avisado = False     # ya se ha dicho que no responde
        self.hilo = None

    def lista(self):
        """Lo ya traído, como lo espera MANDA."""
        return gzip.compress("".join(f + "\n" for f in self.recibidas).encode(), 1)


@contextlib.contextmanager
def conexion(orden, entrada, limite=LIMITE, **opciones):
    """Lanza <orden> (ssh) y le manda <entrada>; se lee de su .stdout. A los <limite> s la corta."""
    proceso = subprocess.Popen(orden, stdin=subprocess.PIPE, stdout=subprocess.PIPE, **opciones)
    reloj = threading.Timer(limite, proceso.kill)
    reloj.start()
    try:
        with contextlib.suppress(BrokenPipeError), proceso.stdin:
            proceso.stdin.write(entrada)
        yield proceso
    finally:
        reloj.cancel()
        proceso.kill()
        proceso.wait()
        proceso.stdout.close()


def usuarios_centro(fichero):
    """usuario en minúsculas → (usuario, nombre, «P» o «A»), de DATOS_USUARIOS de EnciendeAlumno.py."""
    fila = re.compile(r"^\s*\[\s*" + r"\s*,\s*".join(['"([^"]*)"'] * 6), re.MULTILINE)
    try:
        filas = fila.findall(pathlib.Path(fichero).read_text(encoding="utf-8"))
    except OSError:
        return {}
    return {u.lower(): (u, " ".join(n.split()), "P" if t.upper() == "P" else "A") for u, _, _, _, n, t in filas}


class Recolector:
    """La carpeta de capturas del profesor y la lista que lee el visor."""

    def __init__(self, destino, usuarios, equipos=None):
        self.destino = pathlib.Path(destino)
        self.usuarios = usuarios       # lo que da usuarios_centro()
        self.equipos = equipos or {}   # IP corta → nombre del equipo, si es un Ubuntu instalado
        self.vistas = {}               # (usuario, prefijo, IP corta) → cuándo (reloj de este equipo) llegó la última
        self.ocultas = set()           # como las claves de vistas: no salen en el visor
        self.aviso_espacio = False
        (self.destino / "visor").mkdir(parents=True, exist_ok=True)

    def guarda(self, origen, flujo):
        """Escribe las capturas del tar que llega por <flujo>."""
        nuevas = set()       # en un Ubuntu instalado puede haber varios alumnos a la vez
        with tarfile.open(fileobj=flujo, mode="r|") as tar:
            for miembro in tar:
                quieta = SIN_CAMBIOS.fullmatch(miembro.name)
                partes = quieta or CAPTURA.fullmatch(miembro.name)
                if not (partes and miembro.isreg() and miembro.size <= TAM_MAXIMO):
                    continue
                fichero = self.destino / miembro.name
                fichero.parent.mkdir(parents=True, exist_ok=True)
                parcial = fichero.with_name("." + fichero.name)
                with open(parcial, "wb") as salida:
                    shutil.copyfileobj(tar.extractfile(miembro), salida)
                hora = float(miembro.pax_headers.get("mtime", miembro.mtime))
                os.utime(parcial, (hora, hora))
                parcial.rename(fichero)
                quien = partes[1], partes[2], partes[3]
                if quieta:
                    if hora > origen.quietas.get(miembro.name, 0):
                        self.vistas[quien] = time.time()
                    origen.quietas[miembro.name] = hora
                    continue
                origen.recibidas.add(miembro.name)
                if quien not in nuevas:  # el más nuevo de los que le faltaban
                    nuevas.add(quien)
                    if hora > origen.ultima.get(quien, 0):     # si no, es solo atraso: no dice que siga vivo
                        self.vistas[quien] = time.time()
                    origen.ultima[quien] = hora

    def escribe_datos(self):
        """Lista de todas las capturas que hay en <destino>, para el visor.

        Un elemento por usuario y equipo: el mismo usuario puede estar en varios."""
        lista = []
        for carpeta in sorted(self.destino.iterdir()):
            if not carpeta.is_dir() or carpeta.name == "visor":
                continue
            equipos = {}
            for dia in carpeta.glob("*-*/[0-9]*"):
                prefijo, _, ip_corta = dia.parent.name.partition("-")
                grupos, quietos = equipos.setdefault((prefijo, ip_corta), ({}, []))
                for rato in RATO.findall(lee(dia / "sin_cambios.txt")):
                    h, m, s, h2, m2, s2 = map(int, rato)
                    desde = h * 3600 + m * 60 + s
                    dura = (h2 * 3600 + m2 * 60 + s2 - desde) % 86400     # puede pasar de medianoche
                    if dura < 43200:                                      # si no, es que han atrasado el reloj
                        quietos.append([dia.name, desde, dura])
                for fichero in os.listdir(dia):
                    m = NOMBRE_CAPTURA.fullmatch(fichero)
                    if m:
                        segundos = int(m[1]) * 3600 + int(m[2]) * 60 + int(m[3])
                        grupos.setdefault((dia.name, m[4]), []).append(segundos)
            for (prefijo, ip_corta), (grupos, quietos) in sorted(equipos.items()):
                for horas in grupos.values():
                    horas.sort()
                    horas[1:] = [b - a for a, b in zip(horas, horas[1:])]
                if grupos and (carpeta.name, prefijo, ip_corta) not in self.ocultas:
                    lista.append({"u": carpeta.name, "p": prefijo, "i": ip_corta,
                                  "e": "" if prefijo == "ModoRdp" else self.equipos.get(ip_corta, ""),
                                  "n": self.usuarios.get(carpeta.name.lower(), ("", ""))[1],
                                  "v": round(self.vistas.get((carpeta.name, prefijo, ip_corta), 0)),
                                  "g": [{"d": d, "x": x, "t": t} for (d, x), t in sorted(grupos.items())],
                                  "q": sorted(quietos)})
        texto = "datos(" + json.dumps({"generado": round(time.time()), "alumnos": lista}, separators=(",", ":")) + ");\n"
        fichero = self.destino / "visor" / "datos.js"
        parcial = fichero.with_name(".datos.js")
        parcial.write_text(texto)
        parcial.rename(fichero)

    def haz_sitio(self):
        """Borra las capturas más antiguas de este equipo si queda poca memoria."""
        if shutil.disk_usage(self.destino).free >= LIBRE_MINIMO:
            return
        ficheros = sorted(self.destino.glob("*/*-*/[0-9]*/*-*"), key=lambda f: f.stat().st_mtime)
        for f in ficheros[:max(1, len(ficheros) // 10)]:
            f.unlink(missing_ok=True)
            (f.parent / "mini" / (f.stem + ".webp")).unlink(missing_ok=True)
        if not self.aviso_espacio:
            self.aviso_espacio = True
            avisa("AVISO: queda poca memoria. Se van borrando las capturas más antiguas de este equipo.")


def lee(fichero):
    try:
        return fichero.read_text(encoding="ascii", errors="replace")
    except OSError:
        return ""


def avisa(texto):
    print(texto, flush=True)


# =============================================================================
#  Profesor en el Live
# =============================================================================
# Devuelve una cabecera de 64 caracteres con el usuario y, detrás, el tar.
REMOTO = MANDA + r"""
export LC_ALL=C
u="$(sed -n 's/^usuario=//p' /run/iac-modordp/sesion)"
printf '%-64.64s' "$u"
cd "$dir" 2>/dev/null || exit 0
exec 3<&0
manda "$cuantas" -path "./$u/*"
"""


def main():
    dir_alumnos, clave, destino, ssh_config = map(pathlib.Path, sys.argv[1:5])
    intervalo, dir_remoto, fichero_usuarios = int(sys.argv[5]), sys.argv[6], sys.argv[7]
    remoto = f"dir={shlex.quote(dir_remoto)} cuantas={POR_VUELTA}\n{REMOTO}"
    recolector = Recolector(destino, usuarios_centro(fichero_usuarios))
    alumnos = {}
    cerrojo = threading.Lock()

    def recoge(alumno):
        orden = ["ssh", "-F", "none", "-i", str(clave), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
                 "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                 "-o", "LogLevel=ERROR", f"root@{alumno.ip}", remoto]
        try:
            with conexion(orden, alumno.lista(), stderr=subprocess.DEVNULL) as proceso:
                usuario = proceso.stdout.read(64).decode("ascii", "replace").strip()
                if not USUARIO.fullmatch(usuario):
                    return
                alumno.contacto = time.monotonic()
                if usuario != alumno.usuario or alumno.avisado:
                    avisa(f"Alumno conectado: {usuario} ({alumno.ip})")
                    alumno.usuario, alumno.avisado = usuario, False
                    escribe_ssh_config()
                recolector.guarda(alumno, proceso.stdout)
        except (OSError, tarfile.TarError, ValueError):
            pass                     # corte a medias: se sigue en la próxima vuelta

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

    escribe_ssh_config()
    while True:
        inicio = time.monotonic()
        for marca in dir_alumnos.iterdir():
            alumnos.setdefault(marca.name, Origen(marca.name))
        for a in alumnos.values():
            if a.hilo is None or not a.hilo.is_alive():
                a.hilo = threading.Thread(target=recoge, args=(a,), daemon=True)
                a.hilo.start()
            if a.usuario and not a.avisado and inicio - a.contacto > SIN_NOTICIAS:
                a.avisado = True
                avisa(f"AVISO: {a.usuario} ({a.ip}) no responde.")
        recolector.haz_sitio()
        recolector.usuarios = recolector.usuarios or usuarios_centro(fichero_usuarios)
        try:
            recolector.escribe_datos()
        except OSError as error:      # p. ej., una carpeta que alguien borra a la vez
            print(f"Lista del visor: {error}", file=sys.stderr)
        time.sleep(max(1.0, intervalo - (time.monotonic() - inicio)))


if __name__ == "__main__":
    main()
