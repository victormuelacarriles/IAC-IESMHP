#!/usr/bin/env python3
# =============================================================================
#  1e-CapturaPortal.py  —  captura de pantalla por el portal xdg (respaldo)
#
#  Lo usa 1e-ModoRDPcapturas.sh SOLO como respaldo, cuando el API interno de
#  GNOME Shell (org.gnome.Shell.Screenshot, sin flash) no está disponible.
#  Hace una captura NO interactiva por org.freedesktop.portal.Screenshot; el
#  portal escribe el PNG en el home del usuario y aquí se imprime su URI por
#  stdout (el .sh lo mueve al NAS). Este método SÍ muestra el destello.
#
#  Debe ejecutarse DENTRO de la sesión gráfica del usuario del Live (lo lanza
#  el .sh con `como_usuario python3 -I 1e-CapturaPortal.py x`). El argumento es
#  ignorado (se mantiene por compatibilidad con la llamada del .sh).
#  Salida: código 0 e imprime el URI del PNG; código 1 (o 99 si agota 8 s) si
#  no se pudo capturar.
# =============================================================================
import os, sys
from gi.repository import Gio, GLib

destino = sys.argv[1] if len(sys.argv) > 1 else ""
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
token = "iac%d" % os.getpid()
ruta = "/org/freedesktop/portal/desktop/request/%s/%s" % (bus.get_unique_name()[1:].replace(".", "_"), token)
bucle = GLib.MainLoop(); res = {}


def respuesta(c, s, p, i, sg, pr):
    res["r"], res["d"] = pr.unpack(); bucle.quit()


bus.signal_subscribe("org.freedesktop.portal.Desktop", "org.freedesktop.portal.Request",
                     "Response", ruta, None, Gio.DBusSignalFlags.NO_MATCH_RULE, respuesta)
bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch",
              GLib.Variant("(s)", ("type='signal',interface='org.freedesktop.portal.Request',path='%s'" % ruta,)),
              None, Gio.DBusCallFlags.NONE, -1, None)
bus.call_sync("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
              "org.freedesktop.portal.Screenshot", "Screenshot",
              GLib.Variant("(sa{sv})", ("", {"handle_token": GLib.Variant("s", token),
                                             "interactive": GLib.Variant("b", False),
                                             "modal": GLib.Variant("b", False)})),
              GLib.VariantType("(o)"), Gio.DBusCallFlags.NONE, -1, None)


def agotado():
    try:
        bus.call_sync("org.freedesktop.portal.Desktop", ruta, "org.freedesktop.portal.Request",
                      "Close", None, None, Gio.DBusCallFlags.NONE, -1, None)
    except GLib.Error:
        pass
    res["r"] = 99; bucle.quit()


GLib.timeout_add_seconds(8, agotado)
bucle.run()
r = res.get("r"); d = res.get("d") or {}
if r == 0 and "uri" in d:
    sys.stdout.write(d["uri"]); sys.exit(0)
sys.stderr.write("portal respuesta=%s" % r); sys.exit(1)
