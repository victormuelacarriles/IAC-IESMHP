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
#
#  Sin terminal → no pregunta: abre Remmina con la conexión genérica de 1b.
#  La contraseña NUNCA se escribe en el log ni pasa por la línea de comandos.
#  Log: /var/log/IAC-IESMHP/Ubuntu/1d-ModoRDPusuario.sh.log
#  Debe ejecutarse como root. Se puede relanzar a mano (sudo bash ...).
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.2-20261214"   # 1.1: se lanza al pulsar R, a la vez que el resto; abre Remmina; lista de equipos tras validar; 1.2: credenciales para 1e (capturas)

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

# Valores por defecto por si se carga un comun.sh antiguo (copia de la ISO).
DOMINIO_AD="${DOMINIO_AD:-iesmhp.local}"
DCS_AD="${DCS_AD:-10.0.1.48 10.0.1.54}"
FICHERO_USUARIOS_EQUIPOS="${FICHERO_USUARIOS_EQUIPOS:-${RAIZSCRIPTS}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py}"
URL_USUARIOS_EQUIPOS="${URL_USUARIOS_EQUIPOS:-${GITRAW}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py}"
FICHERO_CRED_MODORDP="${FICHERO_CRED_MODORDP:-/run/iac-modordp/credenciales}"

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
# Filas activas (no comentadas) de un usuario → «EQUIPO|IP|usuario|Nombre real»,
# sin repetir equipo. «usuario» tal y como está en la lista (SMRV08, vmuela).
equipos_de() {
    awk -F'"' -v u="${1,,}" '
        /^[[:space:]]*\[[[:space:]]*"/ && tolower($2) == u && !visto[$4]++ {
            nombre = $10; gsub(/[[:space:]]+/, " ", nombre); sub(/ $/, "", nombre)
            print $4 "|" $6 "|" $2 "|" nombre
        }' "$MATRIZ"
}

# ═════════════════════════════════════════════════════════════════════════════
# Comprobación contra el AD: bind LDAP simple, en Python puro (el Live no trae
# ldap3 ni ldap-utils). Contraseña por stdin. Salida: 0 válido, 1 credenciales
# incorrectas (49), 3 el DC rechaza por otro motivo, 2 ningún DC responde.
# Imprime una línea con el servidor y el diagnóstico del AD (data 52e, ...).
# ═════════════════════════════════════════════════════════════════════════════
read -r -d '' PY_BIND <<'PYEOF'
import socket, ssl, sys
usuario, servidores = sys.argv[1], sys.argv[2:]
pw = sys.stdin.buffer.read()

def L(n):
    if n < 0x80:
        return bytes([n])
    b = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(b)]) + b

def T(t, v):
    return bytes([t]) + L(len(v)) + v

# LDAPMessage { messageID 1, BindRequest [APPLICATION 0] { version 3, name, simple [0] } }
PETICION = T(0x30, T(0x02, b"\x01") +
             T(0x60, T(0x02, b"\x03") + T(0x04, usuario.encode()) + T(0x80, pw)))

def lee(f, n):
    d = f.read(n)
    if len(d) != n:
        raise EOFError("respuesta cortada")
    return d

def tlv(b, i):
    t, n = b[i], b[i + 1]
    i += 2
    if n & 0x80:
        k = n & 0x7F
        n = int.from_bytes(b[i:i + k], "big")
        i += k
    return t, b[i:i + n], i + n

def bind(ip, puerto, con_tls):
    s = socket.create_connection((ip, puerto), timeout=3)
    try:
        if con_tls:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            s = ctx.wrap_socket(s)
        s.sendall(PETICION)
        f = s.makefile("rb")
        cab = lee(f, 2)
        n = cab[1]
        if n & 0x80:
            n = int.from_bytes(lee(f, n & 0x7F), "big")
        cuerpo = lee(f, n)
        _, _, i = tlv(cuerpo, 0)                 # messageID
        t, op, _ = tlv(cuerpo, i)
        if t != 0x61:                            # BindResponse
            raise ValueError("respuesta LDAP inesperada (0x%02x)" % t)
        _, rc, i = tlv(op, 0)                    # resultCode
        _, _, i = tlv(op, i)                     # matchedDN
        _, diag, _ = tlv(op, i)                  # diagnosticMessage
        return int.from_bytes(rc, "big"), diag.decode("utf-8", "replace").strip("\x00 ")
    finally:
        s.close()

ultimo = "sin controladores"
for ip in servidores:
    for puerto, con_tls in ((636, True), (389, False)):
        try:
            rc, diag = bind(ip, puerto, con_tls)
        except Exception as e:
            ultimo = "%s:%d %s: %s" % (ip, puerto, type(e).__name__, e)
            continue
        print("%s:%d%s resultado=%d %s" % (ip, puerto, " (TLS)" if con_tls else "", rc, diag))
        sys.exit(0 if rc == 0 else (1 if rc == 49 else 3))
print("Ningún controlador responde (último: %s)" % ultimo)
sys.exit(2)
PYEOF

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
    RES="$(printf '%s' "$PASS" | python3 -c "$PY_BIND" "${USUARIO}@${DOMINIO_AD}" "${SERVIDORES[@]}" 2>&1)"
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
IFS='|' read -r _ _ USUARIO _ <<<"${EQUIPOS[0]}"   # como en la lista (SMRV08)

# Credenciales para 1e-ModoRDPcapturas.sh (montar el NAS con este usuario).
# printf es interno de bash: la contraseña no sale en `ps`. mv = 1e nunca lee
# un fichero a medias.
install -d -m 700 "$(dirname "$FICHERO_CRED_MODORDP")"
( umask 077
  printf 'username=%s\npassword=%s\n' "$USUARIO" "$PASS" > "${FICHERO_CRED_MODORDP}.tmp" \
      && mv -f "${FICHERO_CRED_MODORDP}.tmp" "$FICHERO_CRED_MODORDP" )
PASS=""; unset PASS
_al_log "Credenciales de ${USUARIO} para las capturas en ${FICHERO_CRED_MODORDP}."
cabecera
di ""
log "Usuario ${USUARIO} (${NOMBRE_REAL}) validado en ${DOMINIO_AD}."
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
if [[ $HAY_SESION -eq 1 ]]; then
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
