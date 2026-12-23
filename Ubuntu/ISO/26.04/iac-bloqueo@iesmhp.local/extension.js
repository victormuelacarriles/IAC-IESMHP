// =============================================================================
//  iac-bloqueo@iesmhp.local  —  sin aplicaciones hasta identificarse (modo RDP)
//
//  Mientras exista FICHERO_BLOQUEO, cierra toda ventana que no sea el terminal
//  donde 1d-ModoRDPusuario.sh pregunta el usuario. Actúa sobre las ventanas, no
//  sobre los lanzadores: da igual que la aplicación se abra desde el dock, la
//  lista de aplicaciones, Alt+F2 u otra pestaña del terminal.
//
//  El fichero lo crea 1b-ModoRDP.sh y lo borra 1d al validar al usuario. Está en
//  /run y es de root: el usuario del Live no puede quitarlo. Sin fichero la
//  extensión no hace nada, así que no hace falta deshabilitarla.
//  Contenido: identificadores de otras aplicaciones permitidas, uno por línea
//  (1d pone Remmina cuando no hay terminal para preguntar).
//  La ruta DEBE COINCIDIR con FICHERO_BLOQUEO_MODORDP de comun.sh.
// =============================================================================

import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const FICHERO_BLOQUEO = '/run/iac-modordp-bloqueo';
const TERMINALES = ['org.gnome.ptyxis', 'org.gnome.terminal',
    'gnome-terminal-server', 'org.gnome.console', 'kgx', 'xterm'];
const ESPERA_CLASE_MS = 1000;   // margen para que la ventana diga de qué aplicación es
const ENTRE_AVISOS_MS = 5000;

function lee(ruta) {
    try {
        const [, datos] = Gio.File.new_for_path(ruta).load_contents(null);
        return new TextDecoder().decode(datos);
    } catch (_) {
        return null;
    }
}

export default class IacBloqueoExtension extends Extension {
    enable() {
        this._ultimoAviso = 0;
        this._esperas = new Set();
        global.display.connectObject('window-created',
            (_display, ventana) => this._revisa(ventana, true), this);
        // Lo que ya estuviera abierto al pulsar «R».
        for (const actor of global.get_window_actors())
            this._revisa(actor.meta_window, true);
    }

    disable() {
        global.display.disconnectObject(this);
        for (const id of this._esperas)
            GLib.source_remove(id);
        this._esperas = null;
    }

    _dentroDe(ms, funcion) {
        const id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
            this._esperas.delete(id);
            funcion();
            return GLib.SOURCE_REMOVE;
        });
        this._esperas.add(id);
    }

    _revisa(ventana, puedeEsperar) {
        const permitidas = lee(FICHERO_BLOQUEO);
        if (permitidas === null || !ventana.get_compositor_private())
            return;
        if (ventana.is_override_redirect() ||
            ventana.get_window_type() === Meta.WindowType.DESKTOP)
            return;

        const clase = (ventana.get_wm_class() ?? '').toLowerCase();
        if (!clase && puedeEsperar) {
            // En Wayland la ventana se crea antes de tener identificador.
            this._dentroDe(ESPERA_CLASE_MS, () => this._revisa(ventana, false));
            return;
        }
        if (permitidas.toLowerCase().split('\n').some(p => p.trim() && p.trim() === clase))
            return;
        if (TERMINALES.includes(clase)) {
            // Un solo terminal: el de la pregunta. Los demás se cierran por las
            // buenas, porque comparten proceso con él.
            if (this._hayOtroTerminal(ventana)) {
                console.log('IACBloqueo: se cierra otro terminal (nadie identificado)');
                ventana.delete(global.get_current_time());
                this._avisa();
            }
            return;
        }
        // Los iconos del escritorio (extensión DING) son una ventana más.
        if (lee(`/proc/${ventana.get_pid()}/cmdline`)?.includes('/ding@rastersoft.com/'))
            return;

        console.log(`IACBloqueo: se cierra «${clase || ventana.get_title()}» (nadie identificado)`);
        ventana.kill();
        this._avisa();
    }

    _hayOtroTerminal(ventana) {
        if (ventana.get_window_type() !== Meta.WindowType.NORMAL)
            return false;
        return global.get_window_actors().map(a => a.meta_window).some(otra =>
            otra.get_stable_sequence() < ventana.get_stable_sequence() &&
            otra.get_window_type() === Meta.WindowType.NORMAL &&
            TERMINALES.includes((otra.get_wm_class() ?? '').toLowerCase()));
    }

    _avisa() {
        const ahora = Date.now();
        if (ahora - this._ultimoAviso < ENTRE_AVISOS_MS)
            return;
        this._ultimoAviso = ahora;
        Main.notify('Identifícate primero',
            'Escribe tu usuario y contraseña en el terminal para poder usar el equipo.');
    }
}
