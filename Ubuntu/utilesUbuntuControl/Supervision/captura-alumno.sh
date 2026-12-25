#!/usr/bin/env bash
# =============================================================================
#  captura-alumno.sh  —  captura la pantalla del alumno mientras un profesor supervisa
#
#  No se lanza a mano ni se instala: supervision.py lo envía por SSH a cada Ubuntu
#  instalado y lo arranca como servicio temporal «iac-supervision» (de root o, si root
#  no deja entrar, del propio alumno).
#
#  Cada <intervalo> s mira quién está sentado delante (sesión activa de seat0):
#    - alumno en el escritorio → avisa una vez por sesión y captura;
#    - profesor, pantalla de inicio, bloqueada o consola de texto → no captura.
#  Las sesiones abiertas por RDP no están en seat0: no se capturan.
#
#  Captura sin destello con la extensión iac-captura@iesmhp.local (rol Ansible
#  «supervision»). Sin ella, por el portal, con destello y cada <intervalo_destello> s.
#
#  Guarda en <capturas>, con el esquema del modo RDP:
#    <usuario>/Ubuntu-<IP2>/<aaaammdd>/[mini/]Ubuntu-<usuario>-<IP2>-<fecha>-<hora>.webp
#  Deja en «estado» una línea «usuario|estado|detalle|login». El profesor da señales de
#  vida tocando su fichero en «profes/»: si ninguno lo hace en <sin_profesor> s, termina.
#
#  Uso: captura-alumno.sh <IP2> <capturas> <intervalo> <intervalo_destello> <sin_profesor>
#  Solo anota en el journal los cambios:  journalctl -u iac-supervision
# =============================================================================
set -uo pipefail

IP2="$1"; CAPTURAS="$2"; INTERVALO="$3"; INTERVALO_DESTELLO="$4"; SIN_PROFESOR="$5"
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXT="iac-captura@iesmhp.local"
EXT_DEST="org.gnome.Shell.Extensions.IACCaptura"
EXT_PATH="/org/gnome/Shell/Extensions/IACCaptura"
PERMISOS=(gdbus call --session --dest org.freedesktop.impl.portal.PermissionStore
          --object-path /org/freedesktop/impl/portal/PermissionStore
          --method)
TAM_MAXIMO=$(( 10 * 1024 * 1024 ))   # bytes por captura; el mismo límite que 1f-RecogeCapturas.py
LIBRE_MINIMO=512000                  # KB libres en el disco para seguir capturando

umask 077
mkdir -p "$CAPTURAS"
find "$CAPTURAS" -type f -mtime +7 -delete   # restos de un profesor que no volvió

# ── Quién está sentado ───────────────────────────────────────────────────────
SESION=""; LOGIN=""; UID_AL=""; TIPO_SESION=""; BLOQUEADA=""; ENTORNO=()
quien_esta() {
    local k v clase=""
    SESION="$(loginctl show-seat seat0 -p ActiveSession --value 2>/dev/null)"
    [[ -n "$SESION" ]] || return 1
    while IFS='=' read -r k v; do
        case "$k" in
            Name) LOGIN="$v" ;; User) UID_AL="$v" ;; Class) clase="$v" ;;
            Type) TIPO_SESION="$v" ;; LockedHint) BLOQUEADA="$v" ;;
        esac
    done < <(loginctl show-session "$SESION" -p Name -p User -p Class -p Type -p LockedHint 2>/dev/null)
    [[ "$clase" == user* && "$UID_AL" =~ ^[0-9]+$ ]]
}
# USUARIO y TIPO (P/A) según EnciendeAlumno.py. Quien no esté en la lista cuenta como alumno.
identifica() {
    local login="${LOGIN%%@*}"
    read -r USUARIO TIPO < <(awk -v l="${login,,}" '$1 == l {print $2, $3; exit}' "$D/usuarios")
    [[ -n "${USUARIO:-}" ]] || { USUARIO="${login//[^A-Za-z0-9._-]/_}"; TIPO=A; }
    [[ "$USUARIO" == [A-Za-z0-9_]* ]] || USUARIO="_$USUARIO"
}
# Ejecuta algo en la sesión del alumno, con sus permisos aunque esto sea root.
como_alumno() {
    if (( EUID == 0 )); then
        setpriv --reuid="$UID_AL" --regid="$GID_AL" --clear-groups env -i "${ENTORNO[@]}" "$@" </dev/null
    else
        env "${ENTORNO[@]}" "$@" </dev/null
    fi
}
prepara_entorno() {
    local run="/run/user/$UID_AL"
    [[ -S "$run/bus" ]] || return 1
    GID_AL="$(stat -c %g "$run")"
    ENTORNO=(PATH=/usr/local/bin:/usr/bin:/bin "HOME=$(timeout 5 getent passwd "$UID_AL" | cut -d: -f6)"
             "XDG_RUNTIME_DIR=$run" "DBUS_SESSION_BUS_ADDRESS=unix:path=$run/bus")
    mapfile -t -O "${#ENTORNO[@]}" ENTORNO < <(como_alumno timeout 5 systemctl --user show-environment 2>/dev/null \
        | grep -E '^(WAYLAND_DISPLAY|DISPLAY|XAUTHORITY|LANG|XDG_CURRENT_DESKTOP|XDG_SESSION_TYPE)=')
}

# ── Avisos ───────────────────────────────────────────────────────────────────
notifica() { como_alumno timeout 5 notify-send -u "$1" "$2" "$3" >/dev/null 2>&1; }
# El mismo texto que 1d-ModoRDPusuario.sh. En segundo plano: no frena las capturas.
avisa_alumno() {
    local titulo="Aviso: sesión monitorizada"
    local texto="La sesión va a ser monitorizada por el profesorado del centro.\nCapturas periódicas con acceso permitido al profesor."
    if command -v zenity >/dev/null; then
        como_alumno zenity --warning --title="$titulo" --text="$texto" --no-wrap >/dev/null 2>&1 &
    else
        notifica critical "$titulo" "$(printf '%b' "$texto")"
    fi
}

# ── Captura ──────────────────────────────────────────────────────────────────
METODO=""; MOTIVO=""; FALLOS=0; PERMISO=0; PROXIMA=0
extension_responde() {
    como_alumno timeout 5 gdbus introspect --session --dest "$EXT_DEST" --object-path "$EXT_PATH" >/dev/null 2>&1
}
activa_extension() {
    local i
    extension_responde && return 0
    como_alumno timeout 5 gnome-extensions enable "$EXT" >/dev/null 2>&1 || return 1
    for i in 1 2 3 4 5 6; do extension_responde && return 0; sleep 0.5; done
    return 1
}
elige_metodo() {
    METODO=extension; MOTIVO=""; FALLOS=0; PROXIMA=0
    if [[ ! -d "/usr/share/gnome-shell/extensions/$EXT" ]]; then
        METODO=portal; MOTIVO="falta el rol supervision"
    elif ! como_alumno timeout 5 gnome-extensions info "$EXT" >/dev/null 2>&1; then
        METODO=portal; MOTIVO="debe cerrar sesión y volver a entrar"
    fi
}
# Lo ejecuta el alumno: deja en $1 c.webp y m.webp (o c.png si no se puede convertir).
# shellcheck disable=SC2016
TOMA='
T="$1"; umask 077; mkdir -p "$T" && cd "$T" && rm -f c.png c.webp m.webp || exit 1
if [ "$2" = portal ]; then
    uri="$(timeout 12 python3 -I "$3/1e-CapturaPortal.py" x)" || exit 1
    origen="$(python3 -I -c "import sys, urllib.parse as u; print(u.unquote(u.urlparse(sys.argv[1]).path))" "$uri")"
    mv -f "$origen" c.png || exit 1
else
    [ "$(timeout 10 gdbus call --session --dest "$4" --object-path "$5" --method "$4.Capturar" "$T/c.png")" = "(true,)" ] || exit 1
fi
[ -s c.png ] || exit 1
python3 -I "$3/1e-ConvierteWebp.py" c.png c.webp m.webp >/dev/null && rm -f c.png
exit 0'
# El alumno lee y root escribe: así no se siguen enlaces que haya puesto el alumno.
trae() {   # $1 = fichero de $T, $2 = destino
    como_alumno timeout 10 cat "$T/$1" 2>/dev/null | head -c "$TAM_MAXIMO" > "$2"
    [[ -s "$2" ]] || { rm -f "$2"; return 1; }
}
captura() {
    local fecha dir nombre ext
    T="/run/user/$UID_AL/iac-captura"
    if [[ "$METODO" == portal && $PERMISO -eq 0 ]]; then
        # Sin esto, GNOME preguntaría al alumno en cada captura.
        como_alumno timeout 5 "${PERMISOS[@]}" org.freedesktop.impl.portal.PermissionStore.SetPermission \
            screenshot true screenshot '' "['yes']" >/dev/null 2>&1 && PERMISO=1
    fi
    fecha="$(date '+%Y%m%d-%H%M%S')"
    como_alumno timeout 30 bash -c "$TOMA" toma "$T" "$METODO" "$D" "$EXT_DEST" "$EXT_PATH" >/dev/null 2>&1 || return 1
    dir="$CAPTURAS/$USUARIO/Ubuntu-$IP2/${fecha%-*}"
    nombre="Ubuntu-$USUARIO-$IP2-$fecha"
    mkdir -p "$dir/mini"
    # La miniatura, antes: cuando el profesor ve la captura, ya la tiene.
    trae m.webp "$dir/mini/.$nombre" && mv -f "$dir/mini/.$nombre" "$dir/mini/$nombre.webp"
    for ext in webp png; do
        trae "c.$ext" "$dir/.$nombre" && { mv -f "$dir/.$nombre" "$dir/$nombre.$ext"; break; }
    done
    como_alumno rm -rf "$T"
    [[ -e "$dir/$nombre.$ext" ]]
}

# ── Estado, cambio de alumno y final ─────────────────────────────────────────
ACTUAL=""; ESTADO=""; USUARIO=""; TIPO=""; CAPTURANDO=0
estado() {   # $1 = estado, $2 = detalle
    local linea="$USUARIO|$1|${2:-}|$LOGIN"
    [[ "$linea" != "$ESTADO" ]] || return 0
    ESTADO="$linea"
    echo "$linea"
    printf '%s\n' "$linea" > "$D/estado.nuevo" && mv -f "$D/estado.nuevo" "$D/estado"
}
deja_alumno() {
    local bus="/run/user/$UID_ANTES/bus"
    if (( CAPTURANDO )) && [[ -S "$bus" ]]; then
        UID_AL="$UID_ANTES"
        [[ "$METODO" != extension ]] || como_alumno timeout 5 gnome-extensions disable "$EXT" >/dev/null 2>&1
        (( ! PERMISO )) || como_alumno timeout 5 "${PERMISOS[@]}" \
            org.freedesktop.impl.portal.PermissionStore.DeletePermission screenshot screenshot '' >/dev/null 2>&1
        [[ "${1:-}" != fin ]] || notifica normal "Fin de la supervisión" "Ya no se captura tu pantalla."
    fi
    CAPTURANDO=0; PERMISO=0; METODO=""; ACTUAL=""
}
UID_ANTES=0
termina() {
    trap - EXIT TERM INT
    deja_alumno fin
    rm -rf "$D/profes" "$D/estado"
    exit 0
}
trap termina EXIT TERM INT

ronda() {
    local uid
    if ! quien_esta; then
        [[ -z "$ACTUAL" ]] || deja_alumno
        LOGIN=""; USUARIO=""; estado nadie; return
    fi
    if [[ "$SESION $UID_AL" != "$ACTUAL" ]]; then
        uid="$UID_AL"; deja_alumno; UID_AL="$uid"
        ACTUAL="$SESION $UID_AL"; UID_ANTES="$UID_AL"; identifica
    fi
    [[ "$TIPO" != P ]] || { estado profesor; return; }
    (( EUID == 0 || EUID == UID_AL )) || { estado otro; return; }
    [[ "$TIPO_SESION" != tty ]] || { estado texto; return; }
    [[ "$BLOQUEADA" != yes ]] || { estado bloqueada; return; }
    if (( ! CAPTURANDO )); then
        prepara_entorno || { estado fallo "la sesión aún no está lista"; return; }
        elige_metodo; CAPTURANDO=1; avisa_alumno
    fi
    if (( $(df --output=avail -k "$CAPTURAS" | tail -n1) < LIBRE_MINIMO )); then
        estado fallo "disco del alumno lleno"; return
    fi
    if [[ "$METODO" == extension ]]; then
        if activa_extension && captura; then FALLOS=0; estado ok; return; fi
        (( ++FALLOS < 3 )) || { METODO=portal; MOTIVO="la extensión no responde"; }
        return
    fi
    # Con destello se captura menos, pero se mira igual de a menudo quién está. La 2ª
    # comparación, por si han atrasado el reloj.
    (( SECONDS >= PROXIMA || PROXIMA - SECONDS > INTERVALO_DESTELLO )) || return 0
    PROXIMA=$(( SECONDS + INTERVALO_DESTELLO ))
    if [[ "$MOTIVO" == "la extensión no responde" ]] && extension_responde; then elige_metodo; return; fi
    if captura; then estado destello "$MOTIVO"; else estado fallo "no se puede capturar: $MOTIVO"; fi
}
hay_profesor() { [[ -n "$(find "$D/profes" -type f -newermt "-$SIN_PROFESOR seconds" 2>/dev/null)" ]]; }

while hay_profesor; do
    inicio=$SECONDS
    ronda
    falta=$(( INTERVALO - (SECONDS - inicio) ))
    (( falta <= INTERVALO )) || falta="$INTERVALO"      # por si han cambiado la hora
    (( falta < 1 )) || { sleep "$falta" & wait $!; }    # con wait, atiende enseguida la orden de parar
done
echo "Ningún profesor en $SIN_PROFESOR s: termino."
