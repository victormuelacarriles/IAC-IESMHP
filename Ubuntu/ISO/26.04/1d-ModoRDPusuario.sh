#!/usr/bin/env bash
# =============================================================================
#  1d-ModoRDPusuario.sh  —  Modo RDP: el alumno se identifica con su usuario
#  del dominio y Remmina queda apuntando a SU equipo Linux del aula.
#
#  Lo lanzan 0b-Github.sh (o 1-SetupLiveCD.sh) NADA MÁS pulsar «R», justo
#  después de 1b-ModoRDP.sh, EN SEGUNDO PLANO: él es lo único que se ve en el
#  terminal (habla por /dev/tty) mientras, por detrás y solo al log, siguen la
#  red, el clonado y 1c-ModoRDPresto.sh (SSH, desinstalar). Así el alumno no
#  espera, y sin nadie delante la pregunta no retrasa el SSH (headless).
#  En el caso de 0b corre la copia de la ISO (/iac-iesmhp/): el repo aún no
#  está clonado. Por eso la lista de equipos se busca tras validar al usuario:
#  la del repo si ya está, o se descarga de GitHub.
#
#  Pasos:
#    1. Pregunta en el terminal (/dev/tty) el usuario del dominio y la
#       contraseña (se ven asteriscos, no el texto).
#    2. Lo comprueba contra el Directorio Activo (iesmhp.local) con un bind
#       LDAP simple usuario@iesmhp.local, en 10.0.1.48 y si no responde en
#       10.0.1.54; primero LDAPS (636) y si no, LDAP (389). Se usan IPs y el
#       UPN: no hace falta DNS del dominio. Sin dependencias: Python puro.
#       Si no es correcto (o no tiene equipo asignado), vuelve a preguntar
#       una y otra vez.
#    3. Busca su(s) equipo(s) en DATOS_USUARIOS de EnciendeAlumno.py (la
#       matriz usuario → equipo/IP del proyecto; FICHERO_USUARIOS_EQUIPOS).
#    4. Rehace las conexiones de Remmina: una por equipo asignado (en lugar de
#       la genérica «10.0.32.X-CAMBIAME!») y, con un solo equipo, la abre.
#    5. (v1.2) Deja usuario y contraseña en FICHERO_CRED_MODORDP (/run, tmpfs,
#       solo root, formato credentials= de mount.cifs) para que
#       1e-ModoRDPcapturas.sh monte el NAS con ellas; 1e lo lee y lo borra.
#    6. (v1.5) Cambia el nombre del equipo a «RDP-<usuario>».
#    7. (v1.5) Si es PROFESOR (tipo «P» en DATOS_USUARIOS) lo indica, no deja
#       credenciales (sin ellas 1e no captura) ni muestra el aviso de
#       monitorización, y 1c no desinstala nada. El tipo va en
#       FICHERO_SESION_MODORDP, que leen 1c y 1e.
#    8. (v1.6) A un profesor le devuelve la administración que quitó 1b: sudo y
#       polkit SIN contraseña para el usuario del Live. Para que nadie más lo
#       aproveche, la pantalla se bloquea sola (BLOQUEO_PANTALLA_PROFESOR) y la
#       contraseña del Live pasa a ser la suya del dominio. Si después se
#       identifica un alumno, todo vuelve a como lo dejó 1b.
#    9. (v1.6) Hasta validar a alguien no se puede abrir ninguna aplicación (lo
#       activa 1b): al validar borra FICHERO_BLOQUEO_MODORDP.
#
#  Sin terminal → no pregunta: abre Remmina con la conexión genérica de 1b, que
#  es entonces la única aplicación permitida.
#  La contraseña NUNCA se escribe en el log ni pasa por la línea de comandos.
#  Log: /var/log/IAC-IESMHP/Ubuntu/1d-ModoRDPusuario.sh.log
#  Debe ejecutarse como root. Se puede relanzar a mano (sudo bash ...).
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.6-20261223"   # 1.6: profesor con sudo sin contraseña, su contraseña del dominio en el Live y bloqueo de pantalla; libera las aplicaciones al validar; 1.5: equipo → RDP-<usuario>; profesor: sin capturas ni desinstalar; 1.1: se lanza al pulsar R, a la vez que el resto; abre Remmina; lista de equipos tras validar; 1.2: credenciales para 1e (capturas); 1.3: aviso de monitorización antes de abrir Remmina; 1.4: el bind LDAP, en 1d-BindAD.py aparte

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

# Valores por defecto por si se carga un comun.sh antiguo (copia de la ISO).
DOMINIO_AD="${DOMINIO_AD:-iesmhp.local}"
DCS_AD="${DCS_AD:-10.0.1.48 10.0.1.54}"
FICHERO_USUARIOS_EQUIPOS="${FICHERO_USUARIOS_EQUIPOS:-${RAIZSCRIPTS}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py}"
URL_USUARIOS_EQUIPOS="${URL_USUARIOS_EQUIPOS:-${GITRAW}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py}"
FICHERO_CRED_MODORDP="${FICHERO_CRED_MODORDP:-/run/iac-modordp/credenciales}"
FICHERO_SESION_MODORDP="${FICHERO_SESION_MODORDP:-/run/iac-modordp/sesion}"
CAPTURAS_INTERVALO="${CAPTURAS_INTERVALO:-30}"
FICHERO_BLOQUEO_MODORDP="${FICHERO_BLOQUEO_MODORDP:-/run/iac-modordp-bloqueo}"
BLOQUEO_PANTALLA_PROFESOR="${BLOQUEO_PANTALLA_PROFESOR:-300}"
FICHERO_PASS_LIVE="/root/IAC-ModoRDP-password-ubuntu.txt"   # el mismo que en 1b

# Mismos datos RDP que 1b-ModoRDP.sh (credenciales de gnome-remote-desktop de
# los equipos del aula; luego el alumno entra en GDM con su usuario).
RDP_USUARIO="ubuntu"
RDP_PASSWORD="ubuntu"

# Lectura carácter a carácter correcta con ñ/acentos.
export LC_ALL=C.UTF-8

LOG1D="${RAIZLOG}/1d-ModoRDPusuario.sh.log"
mkdir -p "$RAIZLOG"

# Toda la salida va a la terminal (fd 3, /dev/tty) y al log por separado, en
# orden (stdout, si lo hay, es asíncrono respecto a /dev/tty).
HAY_TTY=0
if [[ -r /dev/tty && -w /dev/tty ]] && ( : </dev/tty ) 2>/dev/null; then
    exec 3<>/dev/tty
    HAY_TTY=1
else
    exec 3>&1
fi
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
_al_log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG1D"; }
log()  { printf "${GREEN}[rdp-usuario][+]${NC} %s\n" "$*" >&3; _al_log "[+] $*"; }
warn() { printf "${YELLOW}[rdp-usuario][!]${NC} %s\n" "$*" >&3; _al_log "[!] $*"; }
di()   { printf '%b\n' "$*" >&3; }   # solo pantalla

[[ $EUID -eq 0 ]] || { warn "Hay que ejecutarlo como root."; exit 1; }
_al_log "=== 1d-ModoRDPusuario.sh (vs$VERSIONSCRIPT) iniciado ==="

# ── Usuario del Live y su sesión gráfica (igual que en 1b) ───────────────────
USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"
getent passwd "$USUARIO_LIVE" >/dev/null || { warn "No existe el usuario del Live '$USUARIO_LIVE'."; exit 1; }
UID_LIVE="$(id -u "$USUARIO_LIVE")"
GID_LIVE="$(id -g "$USUARIO_LIVE")"
HOME_LIVE="$(getent passwd "$USUARIO_LIVE" | cut -d: -f6)"
RUNDIR="/run/user/${UID_LIVE}"
HAY_SESION=0
if [[ -S "$RUNDIR/bus" ]] && loginctl list-sessions --no-legend 2>/dev/null | grep -qw "$USUARIO_LIVE"; then
    HAY_SESION=1
fi
WAYLAND_SOCK="$(cd "$RUNDIR" 2>/dev/null && ls -1 wayland-? 2>/dev/null | head -n1 || true)"
como_usuario() {
    runuser -u "$USUARIO_LIVE" -- env \
        XDG_RUNTIME_DIR="$RUNDIR" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=${RUNDIR}/bus" \
        DISPLAY=":0" ${WAYLAND_SOCK:+WAYLAND_DISPLAY="$WAYLAND_SOCK"} \
        "$@"
}
# ¿Remmina tiene ya una sesión RDP abierta? (entonces no se cierra)
remmina_conectado() {
    ss -Htnp state established '( dport = :3389 )' 2>/dev/null | grep -q '"remmina"'
}

if [[ $HAY_TTY -eq 0 ]]; then
    warn "Sin terminal: no se pregunta el usuario; Remmina con la conexión genérica."
    [[ -e "$FICHERO_BLOQUEO_MODORDP" ]] && echo "org.remmina.Remmina" > "$FICHERO_BLOQUEO_MODORDP"
    if [[ $HAY_SESION -eq 1 ]] && ! pgrep -u "$USUARIO_LIVE" -x remmina >/dev/null; then
        como_usuario setsid -f remmina </dev/null >/dev/null 2>&1 || warn "No se pudo lanzar Remmina."
    fi
    exit 0
fi

# ═════════════════════════════════════════════════════════════════════════════
# Matriz usuario → equipo (DATOS_USUARIOS de EnciendeAlumno.py)
# ═════════════════════════════════════════════════════════════════════════════
# Se busca DESPUÉS de validar al usuario: al pulsar «R» quizá aún no hay red
# ni repo. Primero la del repo (el clonado va por detrás); si no, de GitHub.
MATRIZ=""
MATRIZ_TMP=""
descarga() {   # $1 = destino. El Live puede no traer curl: si falta, wget
    if command -v curl >/dev/null 2>&1; then
        curl -fsS --max-time 20 -o "$1" "$URL_USUARIOS_EQUIPOS"
    else
        wget -q --timeout=20 -O "$1" "$URL_USUARIOS_EQUIPOS"
    fi
}
carga_matriz() {
    [[ -n "$MATRIZ" && -s "$MATRIZ" ]] && return 0
    if [[ -s "$FICHERO_USUARIOS_EQUIPOS" ]]; then
        MATRIZ="$FICHERO_USUARIOS_EQUIPOS"; _al_log "Lista de equipos: $MATRIZ"; return 0
    fi
    if [[ -z "$MATRIZ_TMP" ]]; then
        MATRIZ_TMP="$(mktemp -t iac-usuarios-equipos.XXXXXX)"
        trap 'rm -f "$MATRIZ_TMP"' EXIT
    fi
    if descarga "$MATRIZ_TMP" 2>>"$LOG1D" && [[ -s "$MATRIZ_TMP" ]]; then
        MATRIZ="$MATRIZ_TMP"; _al_log "Lista de equipos descargada de $URL_USUARIOS_EQUIPOS"; return 0
    fi
    _al_log "No se pudo obtener la lista de equipos ($FICHERO_USUARIOS_EQUIPOS ni $URL_USUARIOS_EQUIPOS)."
    return 1
}
# Filas activas (no comentadas) de un usuario → «EQUIPO|IP|usuario|TIPO|Nombre real»
# (TIPO: «P» profesor, «A» alumno; cualquier otra cosa cuenta como alumno),
# sin repetir equipo. «usuario» tal y como está en la lista (SMRV08, vmuela).
equipos_de() {
    awk -F'"' -v u="${1,,}" '
        /^[[:space:]]*\[[[:space:]]*"/ && tolower($2) == u && !visto[$4]++ {
            nombre = $10; gsub(/[[:space:]]+/, " ", nombre); sub(/ $/, "", nombre)
            print $4 "|" $6 "|" $2 "|" (toupper($12) == "P" ? "P" : "A") "|" nombre
        }' "$MATRIZ"
}

# ═════════════════════════════════════════════════════════════════════════════
# Comprobación contra el AD: bind LDAP simple, en Python puro (el Live no trae
# ldap3 ni ldap-utils). El código está en el fichero aparte 1d-BindAD.py (misma
# carpeta que este script, o la copia de la ISO en /iac-iesmhp/). Contraseña por
# stdin. Salida: 0 válido, 1 credenciales incorrectas (49), 3 el DC rechaza por
# otro motivo, 2 ningún DC responde.
# ═════════════════════════════════════════════════════════════════════════════
PY_BIND_FILE="$_DIR/1d-BindAD.py"
[[ -f "$PY_BIND_FILE" ]] || PY_BIND_FILE="/iac-iesmhp/1d-BindAD.py"
[[ -f "$PY_BIND_FILE" ]] \
    || { warn "No se encuentra 1d-BindAD.py (ni en $_DIR ni en /iac-iesmhp): no se puede validar en el dominio."; exit 1; }
_al_log "Validación LDAP con $PY_BIND_FILE"

# Motivo legible a partir del «data XXX» que devuelve el AD con el código 49.
motivo_ad() {
    case "$(grep -oiE 'data [0-9a-f]+' <<<"$1" | awk '{print tolower($2)}')" in
        533)      echo "La cuenta está deshabilitada." ;;
        701)      echo "La cuenta ha caducado." ;;
        775)      echo "La cuenta está bloqueada por demasiados intentos. Avisa al profesor." ;;
        532|773)  echo "La contraseña ha caducado o hay que cambiarla: cámbiala en un equipo del centro." ;;
        530|531)  echo "La cuenta no puede iniciar sesión en este horario o en este equipo." ;;
        *)        echo "Usuario o contraseña incorrectos." ;;
    esac
}

# ── Lectura de la contraseña mostrando asteriscos ────────────────────────────
# Deja el resultado en PASS. Retroceso borra; Ctrl+U borra todo; se ignoran el
# resto de teclas de control y las secuencias de escape (flechas...).
lee_password() {
    local c resto
    PASS=""
    printf '%b' "$1" >&3
    while IFS= read -rsn1 c <&3; do
        case "$c" in
            "")          break ;;                                    # Intro
            $'\x7f'|$'\b')
                if [[ -n "$PASS" ]]; then PASS="${PASS%?}"; printf '\b \b' >&3; fi ;;
            $'\x15')
                while [[ -n "$PASS" ]]; do PASS="${PASS%?}"; printf '\b \b' >&3; done ;;
            $'\e')       # ESC [ ... final  /  ESC O final: se descarta hasta el byte final
                IFS= read -rsn1 -t 0.05 resto <&3 || resto=""
                if [[ "$resto" == "[" || "$resto" == "O" ]]; then
                    while IFS= read -rsn1 -t 0.05 resto <&3; do
                        [[ "$resto" == [@-~] ]] && break
                    done
                fi ;;
            [[:cntrl:]]) ;;
            *)           PASS+="$c"; printf '*' >&3 ;;
        esac
    done
    printf '\n' >&3
}

cabecera() {
    printf '\033[2J\033[H' >&3
    di ""
    di "  ┌──────────────────────────────────────────────────────┐"
    di "  │  ${BOLD}Conexión a tu equipo del aula${NC}                       │"
    di "  │  Identifícate con tu usuario del dominio IESMHP      │"
    di "  │  (el mismo con el que entras en los equipos)         │"
    di "  └──────────────────────────────────────────────────────┘"
}

sleep 1   # que termine de salir lo que 0b mandó por su tee antes de limpiar

# ═════════════════════════════════════════════════════════════════════════════
# Bucle de pregunta: hasta que sea un usuario válido del dominio CON equipo.
# ═════════════════════════════════════════════════════════════════════════════
read -r -a SERVIDORES <<<"$DCS_AD"
USUARIO=""; EQUIPOS=()
AVISO=""
while true; do
    cabecera
    [[ -n "$AVISO" ]] && printf "\n  ${RED}✗ %s${NC}\n" "$AVISO" >&3
    AVISO=""
    # Descarta lo que se tecleara antes de la pregunta.
    while IFS= read -rsn1 -t 0.05 basura <&3; do :; done
    printf '\n  Usuario del dominio: ' >&3
    IFS= read -r USUARIO <&3 || { _al_log "Se cerró la terminal: fin."; exit 0; }
    # Admite SMRV08, IESMHP\SMRV08 y SMRV08@iesmhp.local.
    USUARIO="${USUARIO//[[:space:]]/}"
    USUARIO="${USUARIO##*\\}"
    USUARIO="${USUARIO%%@*}"
    if [[ -z "$USUARIO" ]]; then
        continue
    fi
    if [[ ! "$USUARIO" =~ ^[A-Za-z0-9._-]{1,64}$ ]]; then
        AVISO="El usuario «${USUARIO}» no es válido."
        _al_log "Usuario con caracteres no válidos."
        continue
    fi
    lee_password "  Contraseña: "
    if [[ -z "$PASS" ]]; then
        AVISO="La contraseña no puede estar vacía."
        continue
    fi

    di "\n  Comprobando en el dominio ${DOMINIO_AD}..."
    RES="$(printf '%s' "$PASS" | python3 -I "$PY_BIND_FILE" "${USUARIO}@${DOMINIO_AD}" "${SERVIDORES[@]}" 2>&1)"
    RC=$?
    (( RC == 0 )) || PASS=""   # si vale, se guarda para 1e (capturas en el NAS)
    _al_log "Comprobación de ${USUARIO}: código $RC — $RES"
    case $RC in
        0) ;;
        1) AVISO="$(motivo_ad "$RES")"; sleep 2; continue ;;
        2) AVISO="No se puede contactar con el dominio (${DCS_AD}). Inténtalo de nuevo en un momento."
           sleep 3; continue ;;
        *) AVISO="El dominio no ha aceptado la comprobación: ${RES}"; sleep 3; continue ;;
    esac

    if ! carga_matriz; then
        AVISO="No se pudo obtener la lista de equipos del aula (¿aún sin red?). Inténtalo de nuevo en un momento."
        PASS=""; sleep 3; continue
    fi
    mapfile -t EQUIPOS < <(equipos_de "$USUARIO")
    if (( ${#EQUIPOS[@]} == 0 )); then
        AVISO="${USUARIO} es un usuario correcto, pero no tiene ningún equipo del aula asignado. Avisa al profesor."
        PASS=""; continue
    fi
    break
done

NOMBRE_REAL="${EQUIPOS[0]##*|}"
IFS='|' read -r _ _ USUARIO TIPO _ <<<"${EQUIPOS[0]}"   # como en la lista (SMRV08)

# Quién usa el equipo, para 1c (desinstalar o no) y 1e (capturar o no). Va antes
# que las credenciales. mv = nadie lee un fichero a medias.
install -d -m 700 "$(dirname "$FICHERO_CRED_MODORDP")" "$(dirname "$FICHERO_SESION_MODORDP")"
( umask 077
  printf 'usuario=%s\ntipo=%s\n' "$USUARIO" "$TIPO" > "${FICHERO_SESION_MODORDP}.tmp" \
      && mv -f "${FICHERO_SESION_MODORDP}.tmp" "$FICHERO_SESION_MODORDP" )
# Credenciales para 1e-ModoRDPcapturas.sh (montar el NAS con este usuario); de
# un profesor no se guardan. printf es interno de bash: la contraseña no sale
# en `ps`.
PASS_PROFESOR_OK=0
if [[ "$TIPO" == "P" ]]; then
    rm -f "$FICHERO_CRED_MODORDP"
    # La contraseña del Live pasa a ser la del profesor (para desbloquear la
    # pantalla). Va por stdin y no se guarda: solo queda su hash en /etc/shadow.
    if printf '%s:%s\n' "$USUARIO_LIVE" "$PASS" | chpasswd 2>>"$LOG1D"; then
        PASS_PROFESOR_OK=1
        rm -f "$FICHERO_PASS_LIVE"   # la aleatoria ya no vale
    fi
else
    ( umask 077
      printf 'username=%s\npassword=%s\n' "$USUARIO" "$PASS" > "${FICHERO_CRED_MODORDP}.tmp" \
          && mv -f "${FICHERO_CRED_MODORDP}.tmp" "$FICHERO_CRED_MODORDP" )
    _al_log "Credenciales de ${USUARIO} para las capturas en ${FICHERO_CRED_MODORDP}."
fi
PASS=""; unset PASS
rm -f "$FICHERO_BLOQUEO_MODORDP"   # ya se pueden abrir aplicaciones

# Nombre del equipo: RDP-<usuario>. Un hostname solo admite letras, números y
# guiones (máx. 63). /etc/hosts primero, para que el nombre siempre resuelva.
renombra_equipo() {
    local nombre
    nombre="$(printf 'RDP-%s' "$1" | tr -c 'A-Za-z0-9-' '-' | cut -c1-63)"
    if grep -q '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
        sed -i "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1 ${nombre}/" /etc/hosts
    else
        echo "127.0.1.1 ${nombre}" >> /etc/hosts
    fi
    hostnamectl set-hostname "$nombre" 2>>"$LOG1D" \
        || { echo "$nombre" > /etc/hostname; hostname "$nombre" 2>>"$LOG1D"; }
    if [[ "$(uname -n)" == "$nombre" ]]; then
        log "Nombre del equipo: ${nombre}"
    else
        warn "No se pudo cambiar el nombre del equipo a ${nombre} (sigue siendo $(uname -n))."
    fi
}

# Administración sin contraseña para el profesor. Son dos ficheros propios que se
# ponen o se quitan: el bloqueo de 1b (00-iac-modordp.rules) no se toca, y la
# regla del profesor se evalúa antes por orden alfabético. En sudoers va el
# usuario y no el grupo sudo, para que valga en la sesión ya abierta.
SUDOERS_PROFESOR="/etc/sudoers.d/iac-modordp-profesor"
POLKIT_PROFESOR="/etc/polkit-1/rules.d/00-iac-00-profesor.rules"
da_administracion() {
    local tmp
    tmp="$(mktemp)" || return 1
    echo "${USUARIO_LIVE} ALL=(ALL:ALL) NOPASSWD: ALL" > "$tmp"
    if ! visudo -cf "$tmp" >>"$LOG1D" 2>&1 \
        || ! install -m 440 -o root -g root "$tmp" "$SUDOERS_PROFESOR" 2>>"$LOG1D"; then
        rm -f "$tmp"; return 1
    fi
    rm -f "$tmp"
    mkdir -p "$(dirname "$POLKIT_PROFESOR")"
    cat > "$POLKIT_PROFESOR" <<EOF
// IAC-IESMHP — modo RDP: hay un PROFESOR identificado (lo pone y quita 1d).
polkit.addRule(function(action, subject) {
    if (subject.user == "${USUARIO_LIVE}") return polkit.Result.YES;
});
EOF
    systemctl try-reload-or-restart polkit.service 2>/dev/null || true
}
# $1 = segundos sin uso para bloquear la pantalla; 0 = nunca (como en 1b).
bloqueo_pantalla() {
    [[ $HAY_SESION -eq 1 ]] || return 1
    local activo=true
    [[ "$1" -gt 0 ]] || activo=false
    como_usuario gsettings set org.gnome.desktop.screensaver lock-delay 0 2>>"$LOG1D"
    como_usuario gsettings set org.gnome.desktop.session idle-delay "$1" 2>>"$LOG1D" \
        && como_usuario gsettings set org.gnome.desktop.screensaver lock-enabled "$activo" 2>>"$LOG1D" \
        && como_usuario gsettings set org.gnome.desktop.lockdown disable-lock-screen \
               "$([[ $activo == true ]] && echo false || echo true)" 2>>"$LOG1D"
}
quita_administracion() {
    [[ -e "$SUDOERS_PROFESOR" || -e "$POLKIT_PROFESOR" ]] || return 0
    local pass
    rm -f "$SUDOERS_PROFESOR" "$POLKIT_PROFESOR"
    systemctl try-reload-or-restart polkit.service 2>/dev/null || true
    # Contraseña otra vez aleatoria y pantalla sin bloqueo, como los deja 1b.
    pass="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-16)"
    printf '%s:%s\n' "$USUARIO_LIVE" "$pass" | chpasswd 2>>"$LOG1D"
    ( umask 077; printf '%s:%s\n' "$USUARIO_LIVE" "$pass" > "$FICHERO_PASS_LIVE" )
    bloqueo_pantalla 0
    _al_log "Retirada la administración que tenía el profesor anterior."
}

cabecera
di ""
log "Usuario ${USUARIO} (${NOMBRE_REAL}) validado en ${DOMINIO_AD}."
if [[ "$TIPO" == "P" ]]; then
    log "Eres PROFESOR: no se desinstala ningún programa ni se toman capturas de pantalla."
    if da_administracion; then
        log "Puedes administrar el equipo: sudo no pide contraseña."
    else
        warn "No se pudo activar sudo sin contraseña (ver ${LOG1D})."
    fi
    # Sin su contraseña puesta no se bloquea: no habría forma de desbloquear.
    if [[ $PASS_PROFESOR_OK -eq 1 ]] && bloqueo_pantalla "$BLOQUEO_PANTALLA_PROFESOR"; then
        log "La pantalla se bloquea tras $((BLOQUEO_PANTALLA_PROFESOR / 60)) min sin uso (o con Super+L). Se desbloquea con tu contraseña del dominio."
    else
        warn "No se pudo activar el bloqueo de pantalla: apaga el equipo al terminar."
    fi
else
    quita_administracion
fi
renombra_equipo "$USUARIO"
for e in "${EQUIPOS[@]}"; do
    IFS='|' read -r eq ip _ <<<"$e"
    log "  Equipo asignado: ${eq} (${ip})"
done

# ═════════════════════════════════════════════════════════════════════════════
# Conexiones de Remmina (sustituyen a la genérica de 1b)
# ═════════════════════════════════════════════════════════════════════════════
DIR_PREF="${HOME_LIVE}/.config/remmina"
DIR_CONEX="${HOME_LIVE}/.local/share/remmina"
PREF="${DIR_PREF}/remmina.pref"
for d in "${HOME_LIVE}/.config" "$DIR_PREF" "${HOME_LIVE}/.local" "${HOME_LIVE}/.local/share" "$DIR_CONEX"; do
    install -d -o "$UID_LIVE" -g "$GID_LIVE" -m 700 "$d"
done

# Cifrado de contraseñas de Remmina (igual que en 1b): 3DES-CBC con el secret
# de remmina.pref (bytes 0-23 clave, 24-31 IV), relleno con ceros, base64.
SECRETO="$(grep -m1 '^secret=' "$PREF" 2>/dev/null | cut -d= -f2- || true)"
cifra_remmina() {
    local texto="$1" hex
    hex="$(printf '%s' "$SECRETO" | base64 -d | od -An -v -tx1 | tr -d ' \n')"
    { printf '%s' "$texto"; head -c $(( 8 - ${#texto} % 8 )) /dev/zero; } \
        | openssl enc -des-ede3-cbc -K "${hex:0:48}" -iv "${hex:48:16}" -nopad \
        | base64 -w0
}
PASS_CIFRADA=""
if [[ -n "$SECRETO" ]]; then
    PASS_CIFRADA="$(cifra_remmina "$RDP_PASSWORD")"
fi
[[ -n "$PASS_CIFRADA" ]] || warn "Sin el secret de Remmina (¿no corrió 1b?): Remmina pedirá la contraseña RDP al conectar."

rm -f "$DIR_CONEX"/*.remmina
FICHEROS=()
for e in "${EQUIPOS[@]}"; do
    IFS='|' read -r eq ip _ <<<"$e"
    f="${DIR_CONEX}/rdp_${eq}.remmina"
    cat > "$f" <<EOF
[remmina]
name=${eq} (${USUARIO})
group=
protocol=RDP
server=${ip}
username=${RDP_USUARIO}
password=${PASS_CIFRADA}
domain=
security=
viewmode=4
window_maximize=1
resolution_mode=2
colordepth=99
quality=0
sound=off
cert_ignore=1
ignore-tls-errors=1
disablepasswordstoring=0
enable-autostart=0
EOF
    FICHEROS+=("$f")
    _al_log "Conexión creada: ${eq} (${USUARIO}) → ${ip}  (${f})"
done
chown "$UID_LIVE:$GID_LIVE" "$DIR_CONEX"/*.remmina
chmod 600 "$DIR_CONEX"/*.remmina
log "Remmina configurado con ${#FICHEROS[@]} conexión(es)."

# ═════════════════════════════════════════════════════════════════════════════
# Abrir Remmina: con un equipo, directamente la conexión; con varios, la lista.
# ═════════════════════════════════════════════════════════════════════════════
# Aviso de monitorización (una sola vez, antes de abrir Remmina). Sustituye al
# destello que antes mostraba cada captura. Bloquea hasta que el alumno acepta;
# si no hay zenity, notify-send; si tampoco, por el terminal.
avisa_monitorizacion() {
    local titulo="Aviso: sesión monitorizada"
    local texto="La sesión va a ser monitorizada por el profesorado del centro.\nSe van a guardar capturas de pantalla cada ${CAPTURAS_INTERVALO} segundos."
    if como_usuario sh -c 'command -v zenity >/dev/null 2>&1'; then
        como_usuario zenity --warning --title="$titulo" \
            --text="$texto" --no-wrap 2>/dev/null || true
    elif como_usuario sh -c 'command -v notify-send >/dev/null 2>&1'; then
        como_usuario notify-send -u critical "$titulo" "$(printf '%b' "$texto")" 2>/dev/null || true
    fi
    di ""
    di "  ${YELLOW}${titulo}:${NC}"
    di "  $(printf '%b' "$texto" | sed 's/^/  /')"
}

if [[ $HAY_SESION -eq 1 ]]; then
    [[ "$TIPO" == "P" ]] || avisa_monitorizacion
    if ! remmina_conectado; then
        pkill -u "$USUARIO_LIVE" -x remmina 2>/dev/null && sleep 1
    fi
    if (( ${#FICHEROS[@]} == 1 )); then
        IFS='|' read -r eq ip _ <<<"${EQUIPOS[0]}"
        log "Conectando con ${eq} (${ip})..."
        como_usuario setsid -f remmina -c "${FICHEROS[0]}" </dev/null >/dev/null 2>&1 \
            || warn "No se pudo abrir la conexión: ábrela desde Remmina."
    else
        log "Tienes varios equipos: elige uno en la ventana de Remmina."
        como_usuario setsid -f remmina </dev/null >/dev/null 2>&1 || warn "No se pudo lanzar Remmina."
    fi
    di ""
    di "  En tu equipo, entra con tu usuario del dominio (${USUARIO})."
    di "  Si no conecta, puede que tu equipo esté apagado: avisa al profesor."
    di "  Remmina se puede volver a abrir desde el dock."
else
    warn "Sin sesión gráfica: Remmina queda configurado pero no se abre."
fi

_al_log "=== 1d-ModoRDPusuario.sh finalizado ==="
exit 0
