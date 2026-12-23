#!/usr/bin/env bash
# =============================================================================
#  1e-ModoRDPcapturas.sh  —  Modo RDP: registro de actividad del examen al NAS
#
#  Equipos del aula (propiedad del centro) usados como cliente ligero RDP para
#  una prueba supervisada (carpeta del NAS «PruebaRapidosX3/Actividad»). Este
#  script guarda en el NAS una imagen de la pantalla del examen cada pocos
#  segundos, en la subcarpeta del usuario que se ha identificado en 1d. Es el
#  equivalente a un software de aula/proctoring: lo administra el propietario
#  del equipo, no es oculto (1d ya muestra en el terminal el usuario y su
#  equipo) y solo funciona mientras hay una conexión RDP de examen abierta.
#
#  Arranque: lo lanza 0b-Github.sh (o 1-SetupLiveCD.sh) en modo RDP JUSTO tras
#  clonar/actualizar el repo —lo primero que corre por detrás, antes de 1c—,
#  con setsid (fuera del terminal) y en paralelo a la pregunta de 1d.
#
#  Pasos:
#    1. Asegura cifs-utils (mount.cifs). Si la ISO no lo trae, lo instala
#       (espera el lock de dpkg: 1c instala/purga a la vez).
#    2. Concede de antemano, en el almacén de permisos del usuario del Live, el
#       permiso de captura del portal (si no, GNOME 50/Wayland lo pide la 1ª
#       vez con un diálogo que nadie contestaría).
#    3. Espera las credenciales que 1d deja en FICHERO_CRED_MODORDP (/run, solo
#       root) al validar al usuario; las lee y borra el fichero.
#    4. Localiza el NAS: la .NAS_OCTETO (253) de la red del equipo (10.0.32.x →
#       10.0.32.253; 10.0.72.x → 10.0.72.253) o, si no responde por SMB (445),
#       NAS_IP_RESPALDO (10.0.1.100).
#    5. Monta //NAS/PruebaRapidosX3/Actividad/Capturas con ese usuario del
#       dominio (solo root).
#    6. Cada CAPTURAS_INTERVALO s, SI Remmina tiene una conexión RDP abierta,
#       captura la pantalla completa, la pasa a WebP (1e-ConvierteWebp.py) y la
#       sube como (IP2 = dos últimos octetos de la IP de ESTE equipo, el
#       terminal desde el que se conecta el alumno; no la del equipo remoto):
#         <usuario>/ModoRdp-<IP2>/<aaaammdd>/ModoRdp-<usuario>-<IP2>-<aaaammdd>-<hhmmss>.webp
#
#  Profesores (tipo «P» en EnciendeAlumno.py): 1d lo anota en
#  FICHERO_SESION_MODORDP y no deja credenciales; no se captura nada.
#
#  Headless: nunca pregunta nada. Si el NAS o el montaje fallan, reintenta cada
#  minuto; si se pierde el montaje, lo rehace. Corre hasta que se apaga el
#  equipo. Todo al log; lo principal (NAS, sin conexión, cada captura) también en
#  el terminal del modo RDP, para que el alumno vea si se está grabando.
#  Log: /var/log/IAC-IESMHP/Ubuntu/1e-ModoRDPcapturas.sh.log. Como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.5-20261223"   # 1.5: el alumno ve en su terminal qué pasa con las capturas; 1.4: WebP, carpetas por equipo y día, nada con profesores, y ya no muere al usar el portal (AVISO_PORTAL sin inicializar); 1.3: captura sin flash por la extensión GNOME iac-captura@iesmhp.local (GNOME 50 deniega el API directo: AccessDenied); 1.1: intento por org.gnome.Shell.Screenshot (no vale en GNOME 50); 1.2: Python del portal en 1e-CapturaPortal.py aparte

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

# Valores por defecto por si se carga un comun.sh antiguo (copia de la ISO).
DOMINIO_AD="${DOMINIO_AD:-iesmhp.local}"
DOMINIO_NETBIOS_AD="${DOMINIO_NETBIOS_AD:-IESMHP}"
NAS_OCTETO="${NAS_OCTETO:-253}"
NAS_IP_RESPALDO="${NAS_IP_RESPALDO:-10.0.1.100}"
NAS_RUTA_CAPTURAS="${NAS_RUTA_CAPTURAS:-PruebaRapidosX3/Actividad/Capturas}"
CAPTURAS_INTERVALO="${CAPTURAS_INTERVALO:-30}"
FICHERO_CRED_MODORDP="${FICHERO_CRED_MODORDP:-/run/iac-modordp/credenciales}"
FICHERO_SESION_MODORDP="${FICHERO_SESION_MODORDP:-/run/iac-modordp/sesion}"
PREFIJO_CAPTURAS="${PREFIJO_CAPTURAS:-ModoRdp}"

DIR_RUN="$(dirname "$FICHERO_CRED_MODORDP")"   # /run/iac-modordp (700, root)
PUNTO="${DIR_RUN}/nas"                          # punto de montaje del NAS

LOG1E="${RAIZLOG}/1e-ModoRDPcapturas.sh.log"
mkdir -p "$RAIZLOG"
exec >>"$LOG1E" 2>&1 </dev/null
log()  { echo "$(date '+%F %T') [+] $*"; }
warn() { echo "$(date '+%F %T') [!] $*"; }

# Terminal del modo RDP: el del wrapper de la ISO. El de 0b no vale, porque
# desaparece cuando 0b termina. Se busca al arrancar: después el wrapper se
# convierte en un bash normal y ya no se le reconoce.
TERMINAL_RDP="$(ps -eo tty=,args= | awk '$1 ~ /^pts/ && /bash [^ ]*iac-iesmhp-run\.sh/ {print "/dev/" $1; exit}')"
_al_terminal() {
    [[ -n "$TERMINAL_RDP" && -c "$TERMINAL_RDP" ]] || return 0   # sin terminal, o cerrado
    { timeout 2 printf '\r%s [capturas] %s\r\n' "$(date '+%T')" "$*" > "$TERMINAL_RDP"; } 2>/dev/null || true
}
log_t()  { log "$*";  _al_terminal "$*"; }
warn_t() { warn "$*"; _al_terminal "AVISO: $*"; }

[[ $EUID -eq 0 ]] || { warn "Hay que ejecutarlo como root."; exit 1; }
install -d -m 700 "$DIR_RUN" "$PUNTO"

# Una sola instancia (0b y 1-SetupLiveCD.sh podrían lanzarlo los dos).
exec 9>"${DIR_RUN}/1e.lock"
if ! flock -n 9; then
    log "Ya hay otro 1e-ModoRDPcapturas.sh en marcha: salgo."
    exit 0
fi
log "=== 1e-ModoRDPcapturas.sh (vs$VERSIONSCRIPT) iniciado (PID $$) ==="

# ── Usuario del Live y ejecución dentro de su sesión gráfica (como 1b/1d) ─────
USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"
getent passwd "$USUARIO_LIVE" >/dev/null || { warn "No existe el usuario del Live '$USUARIO_LIVE'."; exit 1; }
UID_LIVE="$(id -u "$USUARIO_LIVE")"
RUNDIR="/run/user/${UID_LIVE}"
como_usuario() {
    local wl
    wl="$(cd "$RUNDIR" 2>/dev/null && ls -1 wayland-? 2>/dev/null | head -n1 || true)"
    runuser -u "$USUARIO_LIVE" -- env \
        XDG_RUNTIME_DIR="$RUNDIR" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=${RUNDIR}/bus" \
        DISPLAY=":0" ${wl:+WAYLAND_DISPLAY="$wl"} \
        "$@"
}

# ═════════════════════════════════════════════════════════════════════════════
# 1. cifs-utils
# ═════════════════════════════════════════════════════════════════════════════
asegura_cifs() {
    command -v mount.cifs >/dev/null 2>&1 && return 0
    log "Instalando cifs-utils (la ISO no lo trae)..."
    local apt=(apt-get -y -q -o DPkg::Lock::Timeout=600)
    DEBIAN_FRONTEND=noninteractive "${apt[@]}" install cifs-utils \
        || { DEBIAN_FRONTEND=noninteractive apt-get -q -o DPkg::Lock::Timeout=600 update || true
             DEBIAN_FRONTEND=noninteractive "${apt[@]}" install cifs-utils || true; }
    command -v mount.cifs >/dev/null 2>&1 && { log "cifs-utils instalado."; return 0; }
    warn "No se pudo instalar cifs-utils."; return 1
}
asegura_cifs || true
modprobe cifs 2>/dev/null || true

# ═════════════════════════════════════════════════════════════════════════════
# 2. Permiso de captura del portal, concedido de antemano (sin diálogo)
#    Tabla «screenshot», app «» (procesos no aislados): permission ['yes'].
# ═════════════════════════════════════════════════════════════════════════════
PS_DEST=org.freedesktop.impl.portal.PermissionStore
PS_PATH=/org/freedesktop/impl/portal/PermissionStore
concede_permiso_captura() {
    como_usuario gdbus call --session --dest "$PS_DEST" --object-path "$PS_PATH" \
        --method "${PS_DEST}.SetPermission" screenshot true screenshot '' "['yes']" \
        >/dev/null 2>&1
}
concede_permiso_captura && log "Permiso de captura concedido en el almacén de permisos." \
    || warn "No se pudo preconceder el permiso de captura (se reintenta antes de cada una)."

# Captura por el portal (no interactivo): código aparte en 1e-CapturaPortal.py
# (misma carpeta que este script, o la copia de la ISO en /iac-iesmhp/). Solo
# se usa como respaldo del método sin flash (ver captura_shell_en).
PY_CAPTURA_FILE="$_DIR/1e-CapturaPortal.py"
[[ -f "$PY_CAPTURA_FILE" ]] || PY_CAPTURA_FILE="/iac-iesmhp/1e-CapturaPortal.py"
[[ -f "$PY_CAPTURA_FILE" ]] \
    || warn "No se encuentra 1e-CapturaPortal.py: sin respaldo por el portal (solo GNOME Shell)."

# Captura SIN flash por la extensión de GNOME Shell «iac-captura@iesmhp.local».
# v1.3: con gdbus directo a org.gnome.Shell.Screenshot GNOME 50 responde
# «AccessDenied: Screenshot is not allowed» (ese API solo atiende a una lista
# blanca de servicios del sistema), así que SIEMPRE se caía al portal (destello).
# La extensión corre dentro del shell —donde Shell.Screenshot no tiene esa
# restricción ni destella— y expone el método D-Bus Capturar(ruta). Se habilita
# una vez (gnome-extensions enable) y se llama como el usuario del Live.
EXT_UUID="iac-captura@iesmhp.local"
EXT_DEST="org.gnome.Shell.Extensions.IACCaptura"
EXT_PATH="/org/gnome/Shell/Extensions/IACCaptura"
# Carpeta de la extensión (repo o copia de la ISO) para instalarla si no está.
EXT_SRC="$_DIR/$EXT_UUID"
[[ -d "$EXT_SRC" ]] || EXT_SRC="/iac-iesmhp/$EXT_UUID"
EXT_USER_DIR="$(getent passwd "$USUARIO_LIVE" | cut -d: -f6)/.local/share/gnome-shell/extensions/$EXT_UUID"

AVISO_PORTAL=0   # 1 = ya se avisó de que se captura por el portal
EXT_LISTA=0   # 1 = la extensión está exportada y lista
asegura_extension() {
    [[ $EXT_LISTA -eq 1 ]] && return 0
    # ¿Ya responde? (la habilitó un arranque anterior)
    if como_usuario gdbus introspect --session --dest "$EXT_DEST" \
            --object-path "$EXT_PATH" >/dev/null 2>&1; then
        EXT_LISTA=1; return 0
    fi
    # Instalar en el home del usuario si no está ni ahí ni en el sistema.
    if [[ ! -d "$EXT_USER_DIR" && -d "$EXT_SRC" ]]; then
        runuser -u "$USUARIO_LIVE" -- mkdir -p "$EXT_USER_DIR" 2>>"$LOG1E" || true
        cp -a "$EXT_SRC/." "$EXT_USER_DIR/" 2>>"$LOG1E" || true
        chown -R "$USUARIO_LIVE": "$EXT_USER_DIR" 2>>"$LOG1E" || true
    fi
    # No validar la versión del shell y habilitar (se carga en caliente en Wayland).
    como_usuario gsettings set org.gnome.shell disable-extension-version-validation true 2>>"$LOG1E" || true
    como_usuario gnome-extensions enable "$EXT_UUID" 2>>"$LOG1E" || true
    # Dar un momento a que el shell la cargue y exporte el nombre.
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if como_usuario gdbus introspect --session --dest "$EXT_DEST" \
                --object-path "$EXT_PATH" >/dev/null 2>&1; then
            EXT_LISTA=1
            log "Extensión de captura sin flash activa ($EXT_UUID)."
            return 0
        fi
        sleep 1
    done
    return 1
}

captura_shell_en() {
    local destino="$1" tmp res
    asegura_extension || return 1
    tmp="$(runuser -u "$USUARIO_LIVE" -- mktemp /tmp/iac-cap-XXXXXX.png 2>/dev/null)" || return 1
    res="$(como_usuario gdbus call --session --dest "$EXT_DEST" \
        --object-path "$EXT_PATH" --method "${EXT_DEST}.Capturar" "$tmp" \
        2>>"$LOG1E")" || { rm -f "$tmp"; EXT_LISTA=0; return 1; }
    # Respuesta esperada: (true,)
    [[ "$res" == "(true,)" && -s "$tmp" ]] || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$destino" 2>/dev/null || { cp -f "$tmp" "$destino" && rm -f "$tmp"; }
    [[ -f "$destino" ]]
}

# Hace una captura en $1 (ruta local). Primero sin flash (GNOME Shell); si no
# está disponible, por el portal, que escribe en el home del usuario del Live y
# devuelve su URI (ese sí muestra destello).
captura_en() {
    local destino="$1" uri origen tmp
    captura_shell_en "$destino" && return 0
    [[ -f "$PY_CAPTURA_FILE" ]] || return 1
    [[ $AVISO_PORTAL -eq 1 ]] || { AVISO_PORTAL=1
        warn "Captura sin flash no disponible: se usa el portal (CON destello). Motivo en las líneas anteriores del log."; }
    concede_permiso_captura
    tmp="$(como_usuario python3 -I "$PY_CAPTURA_FILE" x 2>>"$LOG1E")" || return 1
    uri="$tmp"
    origen="${uri#file://}"; origen="$(python3 -c 'import sys,urllib.parse;sys.stdout.write(urllib.parse.unquote(sys.argv[1]))' "$origen")"
    [[ -f "$origen" ]] || { warn "El portal no dejó el fichero ($uri)."; return 1; }
    mv -f "$origen" "$destino" 2>/dev/null || { cp -f "$origen" "$destino" && rm -f "$origen"; }
    [[ -f "$destino" ]]
}

# ═════════════════════════════════════════════════════════════════════════════
# 3. Credenciales que deja 1d (usuario validado)
# ═════════════════════════════════════════════════════════════════════════════
CRED_USUARIO=""; CRED_PASS=""
lee_credenciales() {
    [[ -s "$FICHERO_CRED_MODORDP" ]] || return 1
    local u p
    u="$(sed -n 's/^username=//p' "$FICHERO_CRED_MODORDP" | head -n1)"
    p="$(sed -n 's/^password=//p' "$FICHERO_CRED_MODORDP" | head -n1)"
    rm -f "$FICHERO_CRED_MODORDP"
    [[ -n "$u" && -n "$p" ]] || { warn "Credenciales incompletas: se descartan."; return 1; }
    CRED_USUARIO="$u"; CRED_PASS="$p"
    log "Credenciales recibidas de 1d: usuario ${CRED_USUARIO}."
    return 0
}
# ¿El usuario identificado en 1d es profesor? (entonces no se captura nada)
es_profesor() { grep -qx 'tipo=P' "$FICHERO_SESION_MODORDP" 2>/dev/null; }
AVISO_PROFESOR=0
avisa_profesor() {
    [[ $AVISO_PROFESOR -eq 1 ]] && return 0
    AVISO_PROFESOR=1
    log "El usuario identificado es PROFESOR: no se toman capturas."
}
log "Esperando a que 1d valide a un usuario..."
until lee_credenciales; do
    es_profesor && avisa_profesor
    sleep 2
done

# ═════════════════════════════════════════════════════════════════════════════
# 4. NAS: .253 de la red del equipo, o el de respaldo
# ═════════════════════════════════════════════════════════════════════════════
responde_smb() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/445" 2>/dev/null; }
ip_local() { hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^10\.' | head -n1; }
busca_nas() {
    local ip red
    ip="$(ip_local)"
    if [[ "$ip" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\. ]]; then
        red="${BASH_REMATCH[1]}"
        if responde_smb "${red}.${NAS_OCTETO}"; then echo "${red}.${NAS_OCTETO}"; return 0; fi
    fi
    if responde_smb "$NAS_IP_RESPALDO"; then echo "$NAS_IP_RESPALDO"; return 0; fi
    return 1
}

# ═════════════════════════════════════════════════════════════════════════════
# 5. Montaje CIFS del recurso de capturas
# ═════════════════════════════════════════════════════════════════════════════
montado() { mountpoint -q "$PUNTO"; }
monta_nas() {
    local nas="$1" dom cred
    montado && return 0
    cred="$(mktemp "${DIR_RUN}/cred.XXXXXX")"
    ( umask 077; printf 'username=%s\npassword=%s\n' "$CRED_USUARIO" "$CRED_PASS" > "$cred" )
    local base="//${nas}/${NAS_RUTA_CAPTURAS%%/*}"            # //NAS/PruebaRapidosX3
    local resto="${NAS_RUTA_CAPTURAS#*/}"                     # Actividad/Capturas
    for dom in "$DOMINIO_NETBIOS_AD" "$DOMINIO_AD" ""; do
        if mount -t cifs "$base" "$PUNTO" \
                -o "credentials=${cred},${dom:+domain=${dom},}uid=0,gid=0,file_mode=0600,dir_mode=0700,vers=3.0,nobrl" \
                2>>"$LOG1E"; then
            rm -f "$cred"
            log_t "NAS montado: ${base} (dominio '${dom:-—}')."
            DIR_USUARIO="${PUNTO}/${resto}/${CRED_USUARIO}"
            mkdir -p "$DIR_USUARIO" 2>>"$LOG1E" \
                || { warn_t "No se pudo crear ${resto}/${CRED_USUARIO} en el NAS."; umount -l "$PUNTO" 2>/dev/null; return 1; }
            log "Subcarpeta de capturas: ${resto}/${CRED_USUARIO}"
            return 0
        fi
    done
    rm -f "$cred"
    warn_t "No se pudo montar ${base} con el usuario ${CRED_USUARIO}."
    return 1
}

# ═════════════════════════════════════════════════════════════════════════════
# 6. Bucle: captura mientras haya una conexión RDP de Remmina abierta
# ═════════════════════════════════════════════════════════════════════════════
remmina_conectado() {
    ss -Htnp state established '( dport = :3389 )' 2>/dev/null | grep -q '"remmina"'
}

# Conversión a WebP: código aparte (misma carpeta, o la copia de la ISO).
PY_WEBP_FILE="$_DIR/1e-ConvierteWebp.py"
[[ -f "$PY_WEBP_FILE" ]] || PY_WEBP_FILE="/iac-iesmhp/1e-ConvierteWebp.py"

# Dos últimos octetos de la IP de este equipo (10.0.33.45 → 33.45).
ip_corta() {
    local ip
    ip="$(ip_local)"
    [[ -n "$ip" ]] || ip="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+(\.[0-9]+){3}$' | head -n1)"
    if [[ -n "$ip" ]]; then echo "${ip#*.*.}"; else echo "sinIP"; fi
}

# Captura, convierte a WebP y copia al NAS. La captura se prepara en local
# (/run, solo root) y al NAS llega ya terminada. Si la conversión fallase se
# sube el PNG original: mejor una captura grande que ninguna.
AVISO_WEBP=0
guarda_captura() {
    local local_png="${DIR_RUN}/captura.png" local_webp="${DIR_RUN}/captura.webp"
    local origen ext ip2 fecha dir destino
    rm -f "$local_png" "$local_webp"
    captura_en "$local_png" || { warn_t "No se pudo capturar (¿sin sesión gráfica o diálogo de permiso?)."; return 1; }
    fecha="$(date '+%Y%m%d-%H%M%S')"
    if nice python3 -I "$PY_WEBP_FILE" "$local_png" "$local_webp" >/dev/null 2>>"$LOG1E" && [[ -s "$local_webp" ]]; then
        origen="$local_webp"; ext=webp
    else
        [[ $AVISO_WEBP -eq 1 ]] || { AVISO_WEBP=1; warn "No se pudo convertir a WebP: se guarda en PNG."; }
        origen="$local_png"; ext=png
    fi
    ip2="$(ip_corta)"
    dir="${DIR_USUARIO}/${PREFIJO_CAPTURAS}-${ip2}/${fecha%-*}"
    destino="${dir}/${PREFIJO_CAPTURAS}-${CRED_USUARIO}-${ip2}-${fecha}.${ext}"
    if mkdir -p "$dir" 2>>"$LOG1E" && cp "$origen" "$destino" 2>>"$LOG1E"; then
        log_t "Captura guardada: ${destino#"${DIR_USUARIO}/"} ($(( $(stat -c %s "$origen") / 1024 )) KB)"
    else
        warn_t "No se pudo guardar la captura en el NAS (${destino})."
    fi
    rm -f "$local_png" "$local_webp"
}

DIR_USUARIO=""
NAS=""
CONECTADO=-1   # -1 = aún no se sabe (el aviso de «sin conexión» sale una vez por corte)
log "Entrando en el bucle de capturas (cada ${CAPTURAS_INTERVALO}s con examen abierto)."
while true; do
    # Si después se identifica un profesor, dejar de capturar y soltar el NAS.
    if es_profesor; then
        avisa_profesor
        if montado; then umount -l "$PUNTO" 2>/dev/null || true; NAS=""; fi
        sleep 5; continue
    fi
    AVISO_PROFESOR=0
    # Si 1d validó a otro usuario, cambiar de credenciales y remontar.
    if lee_credenciales; then
        montado && umount -l "$PUNTO" 2>/dev/null || true
        NAS=""
    fi
    if [[ -z "$NAS" ]] || ! montado; then
        if NAS="$(busca_nas)"; then
            monta_nas "$NAS" || { NAS=""; sleep 60; continue; }
        else
            warn_t "No se encuentra el NAS (.${NAS_OCTETO} ni ${NAS_IP_RESPALDO}). Reintento en 60 s."
            sleep 60; continue
        fi
    fi
    if remmina_conectado; then
        CONECTADO=1
        guarda_captura || true
    elif [[ $CONECTADO -ne 0 ]]; then
        CONECTADO=0
        warn_t "Remmina no está conectado a ningún equipo: no se toman capturas hasta que conecte."
    fi
    sleep "$CAPTURAS_INTERVALO"
done
