// =============================================================================
//  iac-captura@iesmhp.local  —  captura de pantalla SIN destello (modo RDP)
//
//  Extensión de GNOME Shell de uso interno del IES Miguel Herrero. Expone en el
//  bus de sesión el servicio org.gnome.Shell.Extensions.IACCaptura con un único
//  método Capturar(ruta) que guarda un PNG de la pantalla usando la clase nativa
//  Shell.Screenshot, SIN el destello (flash) que muestran tanto el API D-Bus
//  org.gnome.Shell.Screenshot (cuando flash=true) como el portal xdg.
//
//  Por qué una extensión: desde GNOME 41 el servicio org.gnome.Shell.Screenshot
//  solo atiende a una lista blanca de emisores (org.gnome.SettingsDaemon.MediaKeys
//  y el backend del portal), así que ningún proceso externo puede llamarlo. El
//  portal sí está permitido pero pide el destello de forma fija. El código de una
//  extensión corre DENTRO del proceso del shell, donde Shell.Screenshot no tiene
//  esa restricción y el destello es opcional (lo controla este código: no se
//  dispara nunca). Lo invoca 1e-ModoRDPcapturas.sh por D-Bus como el usuario del
//  Live. No hace nada más (sin indicador, sin UI): solo captura cuando se le pide.
// =============================================================================

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const NOMBRE = 'org.gnome.Shell.Extensions.IACCaptura';
const RUTA_OBJETO = '/org/gnome/Shell/Extensions/IACCaptura';

const IFACE = `
<node>
  <interface name="org.gnome.Shell.Extensions.IACCaptura">
    <method name="Capturar">
      <arg type="s" direction="in" name="ruta"/>
      <arg type="b" direction="out" name="ok"/>
    </method>
  </interface>
</node>`;

export default class IacCapturaExtension extends Extension {
    enable() {
        this._dbus = Gio.DBusExportedObject.wrapJSObject(IFACE, this);
        this._dbus.export(Gio.DBus.session, RUTA_OBJETO);
        this._ownerId = Gio.bus_own_name(
            Gio.BusType.SESSION, NOMBRE,
            Gio.BusNameOwnerFlags.REPLACE, null, null, null);
    }

    disable() {
        if (this._ownerId) {
            Gio.bus_unown_name(this._ownerId);
            this._ownerId = 0;
        }
        if (this._dbus) {
            this._dbus.unexport();
            this._dbus = null;
        }
    }

    // Método D-Bus asíncrono: el sufijo «Async» y la firma (params, invocation)
    // es la convención que GJS usa para métodos que terminan con
    // invocation.return_value(...). Captura toda la pantalla, sin cursor y sin
    // flash, al fichero indicado (ruta absoluta).
    CapturarAsync([ruta], invocation) {
        const responder = ok => {
            try {
                invocation.return_value(new GLib.Variant('(b)', [ok]));
            } catch (e) {
                logError(e, 'IACCaptura: no se pudo responder al invocador');
            }
        };

        let stream;
        try {
            const file = Gio.File.new_for_path(ruta);
            stream = file.replace(null, false, Gio.FileCreateFlags.NONE, null);
            const shooter = new Shell.Screenshot();
            // screenshot(include_cursor, stream, callback): sin cursor; el
            // destello NO se dispara (no llamamos a ningún Flashspot).
            shooter.screenshot(false, stream, (obj, res) => {
                try {
                    shooter.screenshot_finish(res);
                    stream.close(null);
                    responder(true);
                } catch (e) {
                    logError(e, 'IACCaptura: fallo al capturar');
                    try {
                        stream.close(null);
                    } catch (_) {
                        // nada
                    }
                    responder(false);
                }
            });
        } catch (e) {
            logError(e, 'IACCaptura: no se pudo iniciar la captura');
            if (stream) {
                try {
                    stream.close(null);
                } catch (_) {
                    // nada
                }
            }
            responder(false);
        }
    }
}
