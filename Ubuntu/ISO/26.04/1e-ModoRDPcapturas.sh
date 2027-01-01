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
#  equipo, y avisa de las capturas). Captura el escritorio completo desde que el
#  alumno se identifica, esté o no Remmina conectado (v1.6).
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
#    6. Cada CAPTURAS_LOCAL_INTERVALO s captura la pantalla completa (con Remmina
#       conectado o no), la pasa a WebP (1e-ConvierteWebp.py) y la guarda en
#       DIR_CAPTURAS_LOCAL, donde se conservan todas hasta apagar. De ahí las
#       recoge el equipo del profesor (1f-RecogeCapturas.py), con una miniatura de
#       cada una (subcarpeta «mini») para su visor. Al NAS no van las miniaturas.
#       No guarda repetidas: los ratos sin cambios quedan en «sin_cambios.txt»
#       (líneas «desde hasta», hhmmss), que también se sube al NAS.
#    7. Aparte, cada CAPTURAS_INTERVALO s sube la última al NAS. Va en otro
#       proceso: un NAS lento o caído no frena las capturas locales.
#
#  En los dos sitios, el mismo esquema (IP2 = dos últimos octetos de la IP de ESTE
#  equipo, el terminal del alumno; no la del equipo remoto):
#    <usuario>/ModoRdp-<IP2>/<aaaammdd>/ModoRdp-<usuario>-<IP2>-<aaaammdd>-<hhmmss>.webp
#
#  Profesores (tipo «P» en EnciendeAlumno.py): 1d lo anota en
#  FICHERO_SESION_MODORDP y no deja credenciales; no se captura nada.
#
#  Según quién se identifique lanza el papel de este equipo en la supervisión:
#  1f-ModoRDPprofesor.sh (profesor) o 1g-ModoRDPalumno.sh (alumno).
#
#  Headless: nunca pregunta nada. Si el NAS o el montaje fallan, reintenta cada
#  minuto; si se pierde el montaje, lo rehace. Corre hasta que se apaga el
#  equipo. Todo al log; lo principal (NAS, cada captura, errores) también en
#  el terminal del modo RDP, para que el alumno vea si se está grabando.
#  Log: /var/log/IAC-IESMHP/Ubuntu/1e-ModoRDPcapturas.sh.log. Como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.9-20270101"   # 1.9: no guarda capturas repetidas; 1.8: miniatura de cada captura para el visor del profesor; 1.7: captura local cada 5 s aparte de la subida al NAS; lanza 1f (profesor) o 1g (alumno); 1.6: captura siempre, esté o no Remmina conectado; 1.5: el alumno ve en su terminal qué pasa con las capturas; 1.4: WebP, carpetas por equipo y día, nada con profesores, y ya no muere al usar el portal (AVISO_PORTAL sin inicializar); 1.3: captura sin flash por la extensión GNOME iac-captura@iesmhp.local (GNOME 50 deniega el API directo: AccessDenied); 1.1: intento por org.gnome.Shell.Screenshot (no vale en GNOME 50); 1.2: Python del portal en 1e-CapturaPortal.py aparte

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
CAPTURAS_LOCAL_INTERVALO="${CAPTURAS_LOCAL_INTERVALO:-5}"
DIR_CAPTURAS_LOCAL="${DIR_CAPTURAS_LOCAL:-/var/lib/iac-capturas}"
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
# ¿Quién se ha identificado en 1d? Vacío si todavía nadie.
usuario_sesion() { sed -n 's/^usuario=//p' "$FICHERO_SESION_MODORDP" 2>/dev/null | head -n1; }
es_profesor()    { grep -qx 'tipo=P' "$FICHERO_SESION_MODORDP" 2>/dev/null; }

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
# 6. Captura local
# ═════════════════════════════════════════════════════════════════════════════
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

# Captura, convierte a WebP y la deja en DIR_CAPTURAS_LOCAL (con mv: nadie la ve a
# medias). Si la conversión fallase se guarda el PNG: mejor grande que ninguna.
AVISO_WEBP=0; AVISO_CAPTURA=0; AVISO_SITIO=0
ULTIMA_CAPTURA="${DIR_RUN}/ultima-captura"   # ruta relativa de la última
COMPARAR="${DIR_RUN}/comparar"   # con qué se compara para no guardar repetidas
VISTA=-100; DESDE=""             # como en Supervision/captura-alumno.sh
sin_cambios() {   # $1 = carpeta, $2 = desde cuándo
    { grep -v "^$2 " "$1/sin_cambios.txt" 2>/dev/null; echo "$2 $(date '+%H%M%S')"; } > "$1/.sin_cambios" \
        && mv -f "$1/.sin_cambios" "$1/sin_cambios.txt"
}
captura_local() {   # $1 = usuario
    local local_png="${DIR_RUN}/captura.png" local_webp="${DIR_RUN}/captura.webp" local_mini="${DIR_RUN}/mini.webp"
    local origen ext ip2 fecha dir nombre r
    rm -f "$local_png" "$local_webp" "$local_mini"
    if ! captura_en "$local_png"; then
        [[ $AVISO_CAPTURA -eq 1 ]] || { AVISO_CAPTURA=1; warn_t "No se pudo capturar (¿sin sesión gráfica o diálogo de permiso?)."; }
        return 1
    fi
    AVISO_CAPTURA=0
    fecha="$(date '+%Y%m%d-%H%M%S')"
    # Otro usuario, o 45 s sin mirar la pantalla: no se compara.
    [[ "$DESDE" == "${DIR_CAPTURAS_LOCAL}/$1/"* ]] && (( SECONDS - VISTA <= 45 )) || { DESDE=""; rm -rf "$COMPARAR"; }
    mkdir -p "$COMPARAR"
    nice python3 -I "$PY_WEBP_FILE" "$local_png" "$local_webp" "$local_mini" "$COMPARAR" >/dev/null 2>>"$LOG1E"
    r=$?
    VISTA=$SECONDS
    # shellcheck disable=SC2086
    if (( r == 3 || r == 4 )); then sin_cambios $DESDE; fi
    if (( r == 3 )); then rm -f "$local_png"; return 0; fi
    if (( r == 0 || r == 4 )) && [[ -s "$local_webp" ]]; then
        origen="$local_webp"; ext=webp
    else
        [[ $AVISO_WEBP -eq 1 ]] || { AVISO_WEBP=1; warn "No se pudo convertir a WebP: se guarda en PNG."; }
        origen="$local_png"; ext=png; rm -rf "$COMPARAR"
    fi
    ip2="$(ip_corta)"
    dir="$1/${PREFIJO_CAPTURAS}-${ip2}/${fecha%-*}"
    nombre="${PREFIJO_CAPTURAS}-$1-${ip2}-${fecha}.${ext}"
    # La miniatura, antes: cuando el profesor ve la captura, ya la tiene.
    mkdir -p "${DIR_CAPTURAS_LOCAL}/${dir}/mini"
    [[ ! -s "$local_mini" ]] || { cp "$local_mini" "${DIR_CAPTURAS_LOCAL}/${dir}/mini/.${nombre%.*}.webp" \
        && mv -f "${DIR_CAPTURAS_LOCAL}/${dir}/mini/.${nombre%.*}.webp" "${DIR_CAPTURAS_LOCAL}/${dir}/mini/${nombre%.*}.webp"; }
    cp "$origen" "${DIR_CAPTURAS_LOCAL}/${dir}/.${nombre}" \
        && mv -f "${DIR_CAPTURAS_LOCAL}/${dir}/.${nombre}" "${DIR_CAPTURAS_LOCAL}/${dir}/${nombre}" \
        && echo "${dir}/${nombre}" > "${ULTIMA_CAPTURA}.tmp" && mv -f "${ULTIMA_CAPTURA}.tmp" "$ULTIMA_CAPTURA"
    (( r == 4 )) || DESDE="${DIR_CAPTURAS_LOCAL}/${dir} ${fecha#*-}"
    rm -f "$local_png" "$local_webp" "$local_mini"
}
# Se conservan todas, pero el Live está en memoria: si queda muy poca (menos de
# 300 MB) se borran las más antiguas antes que dejar el equipo colgado.
haz_sitio() {
    (( $(df --output=avail -k "$DIR_CAPTURAS_LOCAL" | tail -n1) < 307200 )) || return 0
    [[ $AVISO_SITIO -eq 1 ]] || { AVISO_SITIO=1; warn "Queda poca memoria: se borran las capturas locales más antiguas."; }
    find "$DIR_CAPTURAS_LOCAL" -type f -printf '%T@ %p\n' | sort -n | head -n 50 | cut -d' ' -f2- | xargs -r -d '\n' rm -f
}

# ═════════════════════════════════════════════════════════════════════════════
# 7. Subida al NAS (proceso aparte)
# ═════════════════════════════════════════════════════════════════════════════
bucle_nas() {
    local nas="" ultima subida="" destino quieto
    while true; do
        # Si 1d validó a otro usuario, cambiar de credenciales y remontar.
        if lee_credenciales; then
            montado && umount -l "$PUNTO" 2>/dev/null
            nas=""
        fi
        if [[ -z "$CRED_USUARIO" ]]; then sleep 2; continue; fi
        if [[ -z "$nas" ]] || ! montado; then
            if ! nas="$(busca_nas)"; then
                warn_t "No se encuentra el NAS (.${NAS_OCTETO} ni ${NAS_IP_RESPALDO}). Reintento en 60 s."
                sleep 60; continue
            fi
            monta_nas "$nas" || { nas=""; sleep 60; continue; }
        fi
        ultima="$(cat "$ULTIMA_CAPTURA" 2>/dev/null)"
        # Mientras no haya captura nueva, al menos que conste que la pantalla sigue igual.
        quieto="$(dirname "${ultima:-.}")/sin_cambios.txt"
        if [[ -n "$subida" && "$ultima" == "$subida" && "$ultima" == "${CRED_USUARIO}/"* && -n "$(find "${DIR_CAPTURAS_LOCAL}/${quieto}" -newer "$ULTIMA_CAPTURA" 2>/dev/null)" ]]; then
            cp "${DIR_CAPTURAS_LOCAL}/${quieto}" "${DIR_USUARIO}/${quieto#*/}" 2>>"$LOG1E"
            sleep "$CAPTURAS_INTERVALO"; continue
        fi
        # Solo si es nueva y del usuario con el que está montado el NAS.
        if [[ -z "$ultima" || "$ultima" == "$subida" || "$ultima" != "${CRED_USUARIO}/"* ]]; then
            sleep 2; continue
        fi
        destino="${DIR_USUARIO}/${ultima#*/}"
        if mkdir -p "$(dirname "$destino")" 2>>"$LOG1E" && cp "${DIR_CAPTURAS_LOCAL}/${ultima}" "$destino" 2>>"$LOG1E"; then
            log_t "Captura guardada: ${ultima#*/} ($(( $(stat -c %s "$destino") / 1024 )) KB)"
        else
            warn_t "No se pudo guardar la captura en el NAS (${destino})."
        fi
        subida="$ultima"
        sleep "$CAPTURAS_INTERVALO"
    done
}

# ═════════════════════════════════════════════════════════════════════════════
# 8. Bucle principal: el papel de este equipo según quién se identifique
# ═════════════════════════════════════════════════════════════════════════════
# 9>&-: los hijos no heredan el bloqueo de instancia única.
export TERMINAL_RDP
PAPEL=""; PID_PAPEL=""; PID_NAS=""
cambia_papel() {   # $1 = P | A
    [[ "$1" != "$PAPEL" ]] || return 0
    [[ -z "$PID_PAPEL" ]] || { kill "$PID_PAPEL" 2>/dev/null; wait "$PID_PAPEL" 2>/dev/null; }
    # KILL: con TERM habría que esperar a que acabe su sleep.
    [[ -z "$PID_NAS" ]]   || { kill -KILL "$PID_NAS" 2>/dev/null; wait "$PID_NAS" 2>/dev/null; umount -l "$PUNTO" 2>/dev/null; }
    PAPEL="$1"; PID_PAPEL=""; PID_NAS=""
    local script="$_DIR/1g-ModoRDPalumno.sh"
    if [[ "$PAPEL" == P ]]; then
        log "El usuario identificado es PROFESOR: no se toman capturas."
        script="$_DIR/1f-ModoRDPprofesor.sh"
    else
        bucle_nas 9>&- &
        PID_NAS=$!
    fi
    if [[ -f "$script" ]]; then
        setsid bash "$script" 9>&- &
        PID_PAPEL=$!
    else
        warn_t "No se encuentra $(basename "$script"): sin supervisión del profesor."
    fi
}

install -d -m 700 "$DIR_CAPTURAS_LOCAL"
log "Esperando a que 1d valide a un usuario..."
while true; do
    USUARIO_SESION="$(usuario_sesion)"
    if [[ -z "$USUARIO_SESION" ]]; then sleep 2; continue; fi
    if es_profesor; then
        cambia_papel P
        sleep 2; continue
    fi
    cambia_papel A
    INICIO=$SECONDS
    captura_local "$USUARIO_SESION" || true
    haz_sitio
    ESPERA=$(( CAPTURAS_LOCAL_INTERVALO - (SECONDS - INICIO) ))
    (( ESPERA < 1 )) || sleep "$ESPERA" 9>&-
done
