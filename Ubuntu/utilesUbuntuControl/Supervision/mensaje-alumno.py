#!/usr/bin/env python3
# =============================================================================
#  mensaje-alumno.py  —  muestra un mensaje del profesor en la pantalla de un alumno
#
#  No se lanza a mano ni se instala: supervision.py lo envía por SSH, con el texto, a un
#  Ubuntu instalado o a un Live en modo RDP y lo arranca como servicio temporal
#  «iac-mensaje-<id>» (de root o, si root no deja entrar, del propio alumno).
#
#  Es un aviso urgente de GNOME: se ve por encima de una ventana a pantalla completa y con
#  «No molestar», y no se quita solo. Con la pantalla bloqueada, espera a que la desbloquee.
#
#  Está en <mensajes>/<id>/ junto al fichero «texto»; borra esa carpeta y al acabar deja al
#  lado, para el profesor, <id>.leido (lo ha cerrado o ha pulsado) o <id>.fallo.
#
#  Uso: mensaje-alumno.py <login>     (vacío: quien tenga el escritorio abierto, en un Live)
# =============================================================================
import html
import os
import pathlib
import shutil
import subprocess
import sys
import time

AQUI = pathlib.Path(__file__).resolve().parent
ESPERA = 3      # segundos entre comprobaciones de si sigue bloqueada


def loginctl(*orden):
    return subprocess.run(["loginctl", *orden], capture_output=True, text=True, timeout=20).stdout


def escritorio(login):
    """(uid, bloqueada) del escritorio de <login>, o None si no lo tiene abierto."""
    vistas = []
    for linea in loginctl("list-sessions", "--no-legend").splitlines():
        s = dict(l.split("=", 1) for l in loginctl(
            "show-session", linea.split()[0], "-p", "Name", "-p", "User", "-p", "Class", "-p", "Type",
            "-p", "State", "-p", "LockedHint").splitlines() if "=" in l)
        if (s.get("Class", "").startswith("user") and s.get("Type") in ("wayland", "x11")
                and s.get("State") != "closing" and login in ("", s.get("Name"))):
            vistas.append((int(s["User"]), s.get("LockedHint") == "yes"))
    return min(vistas, key=lambda v: v[1], default=None)


def avisa(texto):
    """En la sesión del alumno. → True si lo ha cerrado o ha pulsado."""
    from gi.repository import Gio, GLib       # aquí: esto ya no es root
    servicio, ruta = "org.freedesktop.Notifications", "/org/freedesktop/Notifications"
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    bucle, leido = GLib.MainLoop(), []

    def senal(_bus, _emisor, _ruta, _interfaz, nombre, datos):
        cual, dato = datos.unpack()
        if cual == numero:
            leido.append(nombre == "ActionInvoked" or dato == 2)     # 2: lo ha cerrado él
            bucle.quit()

    for nombre in ("ActionInvoked", "NotificationClosed"):
        bus.signal_subscribe(servicio, servicio, nombre, ruta, None, Gio.DBusSignalFlags.NONE, senal)
    numero, = bus.call_sync(
        servicio, ruta, servicio, "Notify",
        GLib.Variant("(susssasa{sv}i)", (
            "Supervisión del aula", 0, "dialog-information", "Mensaje del profesorado",
            html.escape(texto, quote=False), ["default", "Entendido", "ok", "Entendido"],
            {"urgency": GLib.Variant("y", 2)}, 0)),
        GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE, 20000, None).unpack()
    bucle.run()
    return leido[0]


def muestra(uid, texto):
    """avisa(), en un proceso con los permisos y el entorno del alumno."""
    pid = os.fork()
    if pid:
        return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) == 0
    codigo = 1
    try:
        run = f"/run/user/{uid}"
        if os.geteuid() == 0:
            os.setgroups([])
            os.setgid(os.stat(run).st_gid)
            os.setuid(uid)
        os.environ.clear()
        os.environ.update(PATH="/usr/bin:/bin", LANG="C.UTF-8", XDG_RUNTIME_DIR=run,
                          DBUS_SESSION_BUS_ADDRESS=f"unix:path={run}/bus")
        codigo = 0 if avisa(texto) else 1
    except Exception as error:
        print(f"No se ha podido mostrar: {error}", file=sys.stderr, flush=True)
    finally:
        os._exit(codigo)


def main():
    login = sys.argv[1]
    texto = (AQUI / "texto").read_text(encoding="utf-8")
    shutil.rmtree(AQUI)
    leido = False
    try:
        while (sesion := escritorio(login)) and sesion[1]:
            time.sleep(ESPERA)
        leido = bool(sesion) and muestra(sesion[0], texto)
    finally:
        AQUI.with_name(AQUI.name + (".leido" if leido else ".fallo")).touch()


if __name__ == "__main__":
    main()
