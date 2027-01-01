#!/usr/bin/env bash
# =============================================================================
#  captura-alumno.sh  —  captura la pantalla del alumno mientras un profesor supervisa
#
#  No se lanza a mano ni se instala: supervision.py lo envía por SSH a cada Ubuntu
#  instalado y lo arranca como servicio temporal «iac-supervision» (de root o, si root
#  no deja entrar, del propio alumno).
#
#  Cada <intervalo> s mira quién está sentado delante (sesión activa de seat0) y quién ha
#  entrado por RDP (sesión gráfica sin asiento). Puede haber varios a la vez: cada uno
#  tiene su propio proceso, y uno lento no frena al resto.
#    - alumno en el escritorio → avisa una vez por sesión y captura;
#    - profesor, pantalla de inicio, bloqueada o consola de texto → no captura;
#    - RDP abierto desde un Live en modo RDP que ya se está capturando → tampoco: es la
#      misma pantalla.
#
#  Captura sin destello con la extensión iac-captura@iesmhp.local (rol Ansible
#  «supervision»). Sin ella, por el portal, con destello y cada <intervalo_destello> s.
#
#  Mira la pantalla cada <intervalo> s, pero no guarda capturas repetidas (ver
#  1e-ConvierteWebp.py). Mientras no cambia lo apunta en «sin_cambios.txt», junto a las
#  capturas: una línea «desde hasta» (hhmmss) por rato, la última al día. Así se distingue de
#  que no se haya podido capturar.
#
#  Guarda en <capturas>, con el esquema del modo RDP:
#    <usuario>/Ubuntu-<IP2>/<aaaammdd>/[mini/]Ubuntu-<usuario>-<IP2>-<fecha>-<hora>.webp
#  Deja en «estado» una línea «usuario|estado|detalle|login|sitio» por persona (sitio:
#  local o RDP), o «|nadie|||». El profesor da señales de vida escribiendo su fichero
#  en «profes/» (dentro, las IP de esos Live): si ninguno lo hace en <sin_profesor> s, termina.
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
SEGUIDAS=45                          # s sin mirar la pantalla para no dar por hecho que seguía igual
LIBRE_MINIMO=512000                  # KB libres en el disco para seguir capturando

umask 077
mkdir -p "$CAPTURAS"
find "$CAPTURAS" -type f -mtime +7 -delete   # restos de un profesor que no volvió

# ── Quién hay ────────────────────────────────────────────────────────────────
# Una línea «orden sesión uid sitio tipo bloqueada login» por persona. Si alguien tiene varias
# sesiones cuenta una: su escritorio es el mismo, y la consola de texto solo si no hay otra.
sesiones() {
    local activa s k v login uid clase tipo bloqueada asiento marcha
    activa="$(loginctl show-seat seat0 -p ActiveSession --value 2>/dev/null)"
    for s in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}'); do
        login=""; uid=""; clase=""; tipo=""; bloqueada=no; asiento=""; marcha=""
        while IFS='=' read -r k v; do
            case "$k" in
                Name) login="$v" ;; User) uid="$v" ;; Class) clase="$v" ;; Type) tipo="$v" ;;
                LockedHint) bloqueada="${v:-no}" ;; Seat) asiento="$v" ;; State) marcha="$v" ;;
            esac
        done < <(loginctl show-session "$s" -p Name -p User -p Class -p Type -p LockedHint -p Seat -p State 2>/dev/null)
        [[ "$clase" == user* && "$uid" =~ ^[0-9]+$ && "$marcha" != closing ]] || continue
        if [[ "$s" == "$activa" ]]; then
            [[ "$tipo" == tty ]] && k=2 || k=0
            echo "$k $s $uid local ${tipo:-?} $bloqueada $login"
        elif [[ -z "$asiento" && "$tipo" =~ ^(wayland|x11)$ ]]; then
            echo "1 $s $uid RDP $tipo $bloqueada $login"
        fi
    done | sort -n | awk '!ya[$3]++'
}
# Lo de UID_AL en SESION, SITIO, TIPO_SESION, BLOQUEADA y LOGIN. Falla si ya no está.
SESION=""; LOGIN=""; UID_AL=""; SITIO=""; TIPO_SESION=""; BLOQUEADA=""; ENTORNO=()
mi_sesion() {
    read -r _ SESION _ SITIO TIPO_SESION BLOQUEADA LOGIN < <(sesiones | awk -v u="$UID_AL" '$3 == u')
}
# IP desde la que se ve ahora la sesión RDP: la conexión abierta, que tras iniciar sesión es de un
# proceso del alumno, o, si no la hay, la que la inició.
origen_rdp() {
    local linea
    while read -r linea; do
        [[ "$linea" =~ pid=([0-9]+) && "$(stat -c %u "/proc/${BASH_REMATCH[1]}" 2>/dev/null)" == "$UID_AL" ]] || continue
        awk '{print $4}' <<< "$linea" | sed -E 's/:[0-9]+$//; s/[][]//g; s/^::ffff://'
        return
    done < <(ss -Htnp state established '( sport = :3389 )' 2>/dev/null)
    loginctl show-session "$SESION" -p RemoteHost --value 2>/dev/null | sed 's/^::ffff://'
}
desde_modordp() {
    local ip
    [[ "$SITIO" == RDP ]] && ip="$(origen_rdp)" && [[ -n "$ip" ]] \
        && cat "$D"/profes/* 2>/dev/null | tr ' ' '\n' | grep -xF -- "$ip" >/dev/null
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
    T="$run/iac-captura"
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
T=""            # carpeta de trabajo, del alumno
VISTA=-100      # cuándo se miró su pantalla por última vez (SECONDS)
DESDE=""        # «carpeta hhmmss» de la captura del último cambio; vacío: no comparar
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
# Lo ejecuta el alumno: deja en $1 c.webp y m.webp (o c.png si no se puede convertir). Código 3
# si no hay nada que guardar y 4 si casi no ha cambiado (lo que da 1e-ConvierteWebp.py).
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
[ -n "$6" ] || rm -rf comparar
mkdir -p comparar
python3 -I "$3/1e-ConvierteWebp.py" c.png c.webp m.webp comparar >/dev/null; r=$?
case $r in 0|3|4) rm -f c.png; exit $r ;; esac
rm -rf comparar c.webp
exit 0'
# El alumno lee y root escribe: así no se siguen enlaces que haya puesto el alumno.
trae() {   # $1 = fichero de $T, $2 = destino
    como_alumno timeout 10 cat "$T/$1" 2>/dev/null | head -c "$TAM_MAXIMO" > "$2"
    [[ -s "$2" ]] || { rm -f "$2"; return 1; }
}
sin_cambios() {   # $1 = carpeta, $2 = desde cuándo
    { grep -v "^$2 " "$1/sin_cambios.txt" 2>/dev/null; echo "$2 $(date '+%H%M%S')"; } > "$1/.sin_cambios" \
        && mv -f "$1/.sin_cambios" "$1/sin_cambios.txt"
}
captura() {
    local fecha dir nombre ext r
    (( SECONDS - VISTA <= SEGUIDAS )) || DESDE=""
    if [[ "$METODO" == portal && $PERMISO -eq 0 ]]; then
        # Sin esto, GNOME preguntaría al alumno en cada captura.
        como_alumno timeout 5 "${PERMISOS[@]}" org.freedesktop.impl.portal.PermissionStore.SetPermission \
            screenshot true screenshot '' "['yes']" >/dev/null 2>&1 && PERMISO=1
    fi
    fecha="$(date '+%Y%m%d-%H%M%S')"
    como_alumno timeout 30 bash -c "$TOMA" toma "$T" "$METODO" "$D" "$EXT_DEST" "$EXT_PATH" "$DESDE" >/dev/null 2>&1
    r=$?
    [[ $r == [034] ]] || return 1
    VISTA=$SECONDS
    # shellcheck disable=SC2086
    (( r == 0 )) || sin_cambios $DESDE
    (( r != 3 )) || return 0
    dir="$CAPTURAS/$USUARIO/Ubuntu-$IP2/${fecha%-*}"
    nombre="Ubuntu-$USUARIO-$IP2-$fecha"
    mkdir -p "$dir/mini"
    # La miniatura, antes: cuando el profesor ve la captura, ya la tiene.
    trae m.webp "$dir/mini/.$nombre" && mv -f "$dir/mini/.$nombre" "$dir/mini/$nombre.webp"
    for ext in webp png; do
        trae "c.$ext" "$dir/.$nombre" && { mv -f "$dir/.$nombre" "$dir/$nombre.$ext"; break; }
    done
    como_alumno rm -f "$T/c.webp" "$T/m.webp" "$T/c.png"
    [[ -e "$dir/$nombre.$ext" ]] || { DESDE=""; return 1; }
    (( r != 0 )) || DESDE="$dir ${fecha#*-}"
}

# ── Proceso de cada persona ──────────────────────────────────────────────────
ACTUAL=""; ESTADO=""; USUARIO=""; TIPO=""; CAPTURANDO=0
estado() {   # $1 = estado, $2 = detalle
    local linea="$USUARIO|$1|${2:-}|$LOGIN|$SITIO"
    [[ "$linea" != "$ESTADO" ]] || return 0
    ESTADO="$linea"
    echo "$linea"
    printf '%s\n' "$linea" > "$D/sesiones/.$UID_AL" && mv -f "$D/sesiones/.$UID_AL" "$D/sesiones/$UID_AL"
}
deja_alumno() {
    if (( CAPTURANDO )) && [[ -S "/run/user/$UID_AL/bus" ]]; then
        [[ "$METODO" != extension ]] || como_alumno timeout 5 gnome-extensions disable "$EXT" >/dev/null 2>&1
        (( ! PERMISO )) || como_alumno timeout 5 "${PERMISOS[@]}" \
            org.freedesktop.impl.portal.PermissionStore.DeletePermission screenshot screenshot '' >/dev/null 2>&1
        como_alumno rm -rf "$T"
        [[ "${1:-}" != fin ]] || notifica normal "Fin de la supervisión" "Ya no se captura tu pantalla."
    fi
    CAPTURANDO=0; PERMISO=0; METODO=""; VISTA=-100
}
ronda() {   # falla cuando la persona ya no está
    mi_sesion || return 1
    if [[ "$SESION" != "$ACTUAL" ]]; then
        deja_alumno
        ACTUAL="$SESION"; identifica
    fi
    [[ "$TIPO" != P ]] || { estado profesor; return 0; }
    if desde_modordp; then deja_alumno; estado modordp; return 0; fi
    (( EUID == 0 || EUID == UID_AL )) || { estado otro; return 0; }
    [[ "$TIPO_SESION" != tty ]] || { estado texto; VISTA=-100; return 0; }
    [[ "$BLOQUEADA" != yes ]] || { estado bloqueada; VISTA=-100; return 0; }
    if (( ! CAPTURANDO )); then
        prepara_entorno || { estado fallo "la sesión aún no está lista"; return 0; }
        elige_metodo; CAPTURANDO=1; estado ""; avisa_alumno
    fi
    if (( $(df --output=avail -k "$CAPTURAS" | tail -n1) < LIBRE_MINIMO )); then
        estado fallo "disco del alumno lleno"; return 0
    fi
    if [[ "$METODO" == extension ]]; then
        if activa_extension && captura; then FALLOS=0; estado ok; return 0; fi
        (( ++FALLOS >= 3 )) || return 0
        if ! extension_responde; then METODO=portal; MOTIVO="la extensión no responde"
        elif [[ "$SITIO" == RDP ]]; then estado fallo "no da imagen (¿ha desconectado el RDP?)"
        else estado fallo "no da imagen"; fi
        return 0
    fi
    # Con destello se captura menos, pero se mira igual de a menudo quién está. La 2ª
    # comparación, por si han atrasado el reloj.
    (( SECONDS >= PROXIMA || PROXIMA - SECONDS > INTERVALO_DESTELLO )) || return 0
    PROXIMA=$(( SECONDS + INTERVALO_DESTELLO ))
    if [[ "$MOTIVO" == "la extensión no responde" ]] && extension_responde; then elige_metodo; return 0; fi
    if captura; then estado destello "$MOTIVO"
    elif [[ "$SITIO" == RDP ]]; then estado fallo "$MOTIVO, o ha desconectado el RDP"
    else estado fallo "no se puede capturar: $MOTIVO"; fi
}
espera() {   # $1 = cuándo empezó la vuelta
    local falta=$(( INTERVALO - (SECONDS - $1) ))
    (( falta <= INTERVALO )) || falta="$INTERVALO"      # por si han cambiado la hora
    (( falta < 1 )) || { sleep "$falta" & wait $!; }    # con wait, atiende enseguida la orden de parar
}
# «trap :» y no «trap ""»: una segunda orden de parar no corta la limpieza, y los programas
# que se lancen en ella sí se pueden parar.
termina_persona() {
    trap - EXIT; trap : TERM INT
    deja_alumno "${1:-}"
    rm -f "$D/sesiones/$UID_AL"
    echo "$USUARIO|fin"
    exit 0
}
atiende() {   # $1 = uid
    local inicio
    UID_AL="$1"
    trap 'termina_persona fin' TERM INT; trap termina_persona EXIT
    while inicio=$SECONDS; ronda; do espera "$inicio"; done
}

# ── Principal: un proceso por persona ────────────────────────────────────────
declare -A PROCESOS=()       # uid → pid
termina() {
    local p
    trap - EXIT; trap : TERM INT
    (( ! ${#PROCESOS[@]} )) || kill "${PROCESOS[@]}" 2>/dev/null
    for p in "${PROCESOS[@]}"; do
        while kill -0 "$p" 2>/dev/null; do wait "$p"; done
    done
    rm -rf "$D/profes" "$D/sesiones" "$D"/estado*
    exit 0
}
reparte() {
    local uid
    for uid in "${!PROCESOS[@]}"; do
        kill -0 "${PROCESOS[$uid]}" 2>/dev/null || unset "PROCESOS[$uid]"
    done
    while read -r _ _ uid _; do
        [[ -n "${PROCESOS[$uid]:-}" ]] || { atiende "$uid" & PROCESOS[$uid]=$!; }
    done < <(sesiones)
}
junta_estados() {
    cat "$D"/sesiones/* > "$D/estado.nuevo" 2>/dev/null
    if [[ ! -s "$D/estado.nuevo" ]]; then
        (( ! ${#PROCESOS[@]} )) || return 0      # acaban de empezar
        echo "|nadie|||" > "$D/estado.nuevo"
    fi
    mv -f "$D/estado.nuevo" "$D/estado"
}
hay_profesor() { [[ -n "$(find "$D/profes" -type f -newermt "-$SIN_PROFESOR seconds" 2>/dev/null)" ]]; }

rm -rf "$D/sesiones"; mkdir -p "$D/sesiones"
trap termina EXIT TERM INT
while hay_profesor; do
    vuelta=$SECONDS
    reparte
    junta_estados
    espera "$vuelta"
done
echo "Ningún profesor en $SIN_PROFESOR s: termino."
