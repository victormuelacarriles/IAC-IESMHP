#!/usr/bin/env python3
# =============================================================================
#  1e-CapturaSinFlash.py  —  captura de pantalla SIN destello (GNOME Shell)
#
#  Lo usa 1e-ModoRDPcapturas.sh como método principal. Llama al API interno
#  org.gnome.Shell.Screenshot.Screenshot(include_cursor=false, flash=false, ruta).
#
#  Por qué hace falta este fichero (2026-12-14): desde GNOME 41 ese API solo
#  atiende a procesos que tienen en el bus de sesión uno de los nombres de su
#  lista blanca (org.gnome.Screenshot, los backends del portal...). Un
#  «gdbus call» normal recibe «AccessDenied: Screenshot is not allowed»
#  (comprobado en GNOME Shell 50.1) y 1e caía al portal, que SÍ destella.
#  Aquí se reclama primero el nombre org.gnome.Screenshot (en el Live está
#  libre: gnome-screenshot no está en marcha) y después se pide la captura.
#
#  Debe ejecutarse DENTRO de la sesión gráfica del usuario del Live (lo lanza
#  el .sh con `como_usuario python3 -I 1e-CapturaSinFlash.py <ruta.png>`).
#  Salida: código 0 si dejó el PNG en <ruta.png>; 1 si no se pudo (el .sh cae
#  entonces al portal). El motivo va a stderr (al log de 1e).
# =============================================================================
import sys
import time
from gi.repository import Gio, GLib

if len(sys.argv) < 2:
    sys.stderr.write("uso: 1e-CapturaSinFlash.py <ruta.png>\n"); sys.exit(1)
ruta = sys.argv[1]

NOMBRE = "org.gnome.Screenshot"
DBUS = ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus")

bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)

# RequestName con DO_NOT_QUEUE (4): 1 = dueño, 4 = ya lo tiene otro (entonces
# ese otro es gnome-screenshot y nosotros no estamos en la lista blanca).
try:
    r = bus.call_sync(*DBUS, "RequestName", GLib.Variant("(su)", (NOMBRE, 4)),
                      GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE, -1, None).unpack()[0]
except GLib.Error as e:
    sys.stderr.write("RequestName falló: %s\n" % e.message); sys.exit(1)
if r != 1:   # el nombre se libera solo al terminar este proceso
    sys.stderr.write("No se pudo reclamar %s (RequestName=%d)\n" % (NOMBRE, r)); sys.exit(1)

# GNOME Shell se entera del nuevo dueño por una señal del bus: puede tardar
# unas décimas, así que se reintenta un poco si contesta AccessDenied.
ultimo = ""
for _ in range(10):
    try:
        ok, fichero = bus.call_sync(
            "org.gnome.Shell.Screenshot", "/org/gnome/Shell/Screenshot",
            "org.gnome.Shell.Screenshot", "Screenshot",
            GLib.Variant("(bbs)", (False, False, ruta)),   # sin cursor, SIN flash
            GLib.VariantType("(bs)"), Gio.DBusCallFlags.NONE, 15000, None).unpack()
        if ok:
            sys.exit(0)
        ultimo = "Screenshot devolvió false (%s)" % fichero
        break
    except GLib.Error as e:
        ultimo = e.message
        if "AccessDenied" not in ultimo and "not allowed" not in ultimo:
            break
        time.sleep(0.2)

sys.stderr.write("Captura sin flash no disponible: %s\n" % ultimo)
sys.exit(1)
