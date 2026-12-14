#!/usr/bin/env bash
# =============================================================================
#  0b-Github.sh
#  Script de personalización embebido en la ISO.
#  Se ejecuta como early-command desde el entorno live de Ubuntu.
#  LO PRIMERO pregunta el modo (sin esperar a red ni a GitHub):
#    I / nada → Instalación: red, hora, git, SSH del Live, clona el repo y
#               lanza 1-SetupLiveCD.sh.
#    R        → RDP: lanza YA la copia de la ISO de 1b-ModoRDP.sh (configura
#               Remmina y bloquea la administración) y, en segundo plano, la
#               de 1d-ModoRDPusuario.sh (pregunta el usuario del dominio y abre
#               Remmina con su equipo): desde ahí lo único que se ve en el
#               terminal es 1d. Por detrás, solo al log: red, hora, clonado y
#               1c-ModoRDPresto.sh (del repo o, sin él, el de la ISO). Al
#               final espera a que 1d termine (v1.6).
#  Si el equipo arrancó en BIOS/Legacy (sin /sys/firmware/efi) solo se ofrece
#  el modo RDP: la instalación exige UEFI. Se avisa y no se pregunta (v1.9).
# =============================================================================
set -euo pipefail

# Versión de ESTE fichero. Va embebido en la ISO: sirve para saber, por el log,
# con qué ISO se arrancó el equipo. Subirla en cada cambio (y regenerar la ISO).
VERSIONSCRIPT="1.9-20261214-modoRDP"   # 1.9: placa arrancada en BIOS/Legacy → solo RDP (con aviso); 1.5: RDP por defecto con IP dinámica en 10.0.33.0/24 (AulaESO); 1.6: RDP pregunta el usuario (1d) a la vez que el resto; 1.7: 1e (capturas al NAS) tras clonar, antes de 1c; 1.8: modo por defecto por MAC en macs.csv (no registrada → RDP), git ya en la ISO

# Segundos que se espera la elección de modo antes de seguir con «Instalación».
ESPERA_MODO=30
# Copia de 1b-ModoRDP.sh (con comun.sh y Autorizados.txt) que 0a-CreaISO.sh mete
# en la ISO. El modo RDP usa la del repo si se pudo clonar; si no, esta.
RDP_EMBEBIDO="/iac-iesmhp/1b-ModoRDP.sh"
RDP_RESTO_EMBEBIDO="/iac-iesmhp/1c-ModoRDPresto.sh"
RDP_USUARIO_EMBEBIDO="/iac-iesmhp/1d-ModoRDPusuario.sh"
RDP_CAPTURAS_EMBEBIDO="/iac-iesmhp/1e-ModoRDPcapturas.sh"
PID_1D=""          # 1d-ModoRDPusuario.sh en segundo plano (0b lo espera al salir)
RDP_RAPIDO_PENDIENTE=0   # 1 = la ISO no traía 1b: se lanza el del repo tras clonar
REPO_OK=1          # 0 = no se pudo clonar/actualizar el repo (solo tolerado en RDP)

# ── BLOQUE DE ARRANQUE (única duplicación inevitable del proyecto) ───────────
# 0b-Github.sh corre en el Live CD ANTES de clonar el repo, así que todavía no
# puede hacer `source comun.sh` (aún no existe en disco). Estos dos valores son
# los ÚNICOS que se repiten fuera de comun.sh y DEBEN COINCIDIR con los de
# Ubuntu/ISO/26.04/comun.sh. Todo lo demás (SCRIPT_INSTALL, rutas...) se obtiene
# cargando comun.sh tras clonar (ver más abajo).
GITHUB_USER="victormuelacarriles"
REPO="IAC-IESMHP"
# ─────────────────────────────────────────────────────────────────────────────
GITREPO="https://github.com/${GITHUB_USER}/${REPO}.git"
DESTDIR="/opt/${REPO}"

RAIZLOG="/var/log/${REPO}/Ubuntu"
LOG0B="${RAIZLOG}/0b-Github.sh.log"

#export DISPLAY=:0
#export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/999/bus
#zenity --info --text="Configurando..." --timeout=3 || true
# Authorization required, but no authorization protocol specified

# ─────────────── Colores ───────────────
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log()  { echo -e "${GREEN}[perso][+]${NC} $*"; }
warn() { echo -e "${YELLOW}[perso][!]${NC} $*"; }
err()  { echo -e "${RED}[perso][✗]${NC} $*" >&2; exit 1; }

# ─────────────── Log persistente ───────
mkdir -p "$RAIZLOG"
exec > >(tee -a "$LOG0B") 2>&1

log "=== 0b-Github.sh (vs$VERSIONSCRIPT) iniciado: $(date) ==="
log "REPO=$REPO  GITREPO=$GITREPO  DESTDIR=$DESTDIR"
log "Kernel: $(uname -r)  CPU: $(nproc) cores  RAM: $(free -h | awk '/^Mem:/{print $2}')"

# ─────────────── Modo por defecto según macs.csv ──
# Antes de preguntar se mira si la MAC del equipo está en macs.csv (la ÚLTIMA
# versión, descargada de GitHub: aquí el repo aún no está clonado):
#   · MAC registrada en macs.csv  → equipo del proyecto  → por defecto INSTALACIÓN
#   · MAC NO registrada           → equipo sin registrar → por defecto RDP
#     (cliente ligero de examen; además RDP no toca los discos: por seguridad
#      es también el modo por defecto si NO se puede comprobar la lista).
# macs.csv: primero de GitHub (GITRAW); si no hay red, la copia que 0a mete en la
# ISO (/iac-iesmhp/macs.csv, puede estar algo desfasada).
GITRAW_ARRANQUE="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/refs/heads/main"
URL_MACS="${GITRAW_ARRANQUE}/macs.csv"
MACS_EMBEBIDO="/iac-iesmhp/macs.csv"
ESPERA_IP=10
MODO_DEFECTO="RDP"     # por defecto RDP; pasa a Instalación solo si la MAC está en la lista

# MACs físicas del equipo (minúsculas), sin loopback ni interfaces virtuales.
mis_macs() {
    local f ifz mac
    for f in /sys/class/net/*/address; do
        ifz="$(basename "$(dirname "$f")")"
        [[ "$ifz" == "lo" ]] && continue
        [[ -e "/sys/class/net/${ifz}/device" ]] || continue   # solo tarjetas físicas
        mac="$(tr 'A-F' 'a-f' < "$f" 2>/dev/null || true)"
        [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ && "$mac" != "00:00:00:00:00:00" ]] && echo "$mac"
    done
}

# Espera breve a tener IPv4 (para poder bajar macs.csv de GitHub).
for (( i=0; i<ESPERA_IP; i++ )); do
    ip -4 -o addr show scope global 2>/dev/null | grep -q . && break
    sleep 1
done

# Obtener macs.csv: GitHub (la última) → copia de la ISO.
MACS_TMP="$(mktemp)"
MACS_OK=0
if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 20 -o "$MACS_TMP" "$URL_MACS" 2>/dev/null && [[ -s "$MACS_TMP" ]]; then
    MACS_OK=1; log "macs.csv descargado de GitHub para decidir el modo por defecto."
elif command -v wget >/dev/null 2>&1 && wget -q --timeout=20 -O "$MACS_TMP" "$URL_MACS" 2>/dev/null && [[ -s "$MACS_TMP" ]]; then
    MACS_OK=1; log "macs.csv descargado de GitHub (wget) para decidir el modo por defecto."
elif [[ -s "$MACS_EMBEBIDO" ]]; then
    cp -f "$MACS_EMBEBIDO" "$MACS_TMP"; MACS_OK=1
    warn "No se pudo bajar macs.csv de GitHub; uso la copia de la ISO (${MACS_EMBEBIDO}, puede estar desfasada)."
else
    warn "No hay macs.csv (ni GitHub ni ISO): no se puede comprobar la MAC → por defecto RDP."
fi

MAC_EN_CSV=0
MIS_MACS="$(mis_macs | paste -sd' ' - || true)"
if [[ $MACS_OK -eq 1 ]]; then
    # Primer campo (MAC), en minúsculas, de las filas no comentadas.
    mapfile -t MACS_REG < <(grep -vE '^[[:space:]]*#' "$MACS_TMP" 2>/dev/null \
        | awk -F',' '{gsub(/[[:space:]]/,"",$1); if ($1!="" && tolower($1)!="mac") print tolower($1)}' || true)
    for m in $MIS_MACS; do
        for r in "${MACS_REG[@]:-}"; do
            [[ -n "$r" && "$m" == "$r" ]] && { MAC_EN_CSV=1; MAC_HALLADA="$m"; break 2; }
        done
    done
fi
rm -f "$MACS_TMP"

if [[ $MAC_EN_CSV -eq 1 ]]; then
    MODO_DEFECTO="Instalacion"
    log "MAC ${MAC_HALLADA} registrada en macs.csv → modo por defecto: Instalación."
else
    MODO_DEFECTO="RDP"
    log "MAC del equipo (${MIS_MACS:-ninguna}) NO está en macs.csv → modo por defecto: RDP."
fi

# ─────────────── Arranque UEFI o BIOS ──
# La ISO arranca en las dos (v1.7 de 0a-CreaISO.sh), pero la instalación
# (particionado GPT + EFI, grub-efi) solo funciona en UEFI: en BIOS/Legacy el
# único modo posible es RDP, aunque la MAC esté en macs.csv.
ESPERA_AVISO_BIOS=10   # segundos que se deja leer el aviso (una tecla lo salta)
if [[ -d /sys/firmware/efi ]]; then
    ARRANQUE="UEFI"
    log "Arranque: UEFI → modos Instalación y RDP disponibles."
else
    ARRANQUE="BIOS"
    MODO_DEFECTO="RDP"
    warn "Arranque: BIOS/Legacy (no hay /sys/firmware/efi) → SOLO modo RDP; la instalación necesita UEFI."
fi

# ─────────────── Elección de modo ──────
# «I» → Instalación: la cadena normal (1-SetupLiveCD.sh).
# «R» → RDP: el Live queda como cliente ligero (1b-ModoRDP.sh), sin tocar discos.
# Sin tecla en ESPERA_MODO s → MODO_DEFECTO (ver arriba). Headless: vence la
# espera y se aplica el modo por defecto. Sin terminal (/dev/tty no se puede
# abrir) no se pregunta: modo por defecto directamente.
# Se lee de /dev/tty porque el stdin de este script es /dev/null (bug 2026-09-25);
# la cuenta atrás va solo a la terminal, la decisión queda en el log.
MODO="$MODO_DEFECTO"
if [[ "$MODO_DEFECTO" == "RDP" ]]; then
    TXT_DEFECTO="RDP"
    LINEA_AULA='  │  Equipo no registrado: por defecto RDP      │\n'
    LINEA_I='  │    [I] Instalación                          │\n'
    LINEA_R='  │    [R] RDP          (por defecto)           │\n'
else
    TXT_DEFECTO="Instalación"
    LINEA_AULA=""
    LINEA_I='  │    [I] Instalación  (por defecto)           │\n'
    LINEA_R='  │    [R] RDP          (cliente ligero)        │\n'
fi
if [[ "$ARRANQUE" == "BIOS" ]]; then
    # Sin pregunta: solo se avisa (y se deja leer unos segundos; headless no
    # espera a nadie, vence el plazo y sigue en RDP).
    if [[ -r /dev/tty && -w /dev/tty ]] && ( : </dev/tty ) 2>/dev/null; then
        exec 3<>/dev/tty
        printf '\n  ┌─────────────────────────────────────────────┐\n' >&3
        printf   '  │  AVISO: la placa ha arrancado en modo BIOS  │\n' >&3
        printf   '  │  (Legacy/CSM), no en UEFI.                  │\n' >&3
        printf   '  │                                             │\n' >&3
        printf   '  │  Solo está disponible el modo RDP.          │\n' >&3
        printf   '  │  Para INSTALAR, activa UEFI en la BIOS y    │\n' >&3
        printf   '  │  vuelve a arrancar desde el USB.            │\n' >&3
        printf   '  └─────────────────────────────────────────────┘\n' >&3
        for (( seg=ESPERA_AVISO_BIOS; seg>0; seg-- )); do
            printf '\r  Entrando en modo RDP en %2d s (pulsa una tecla para seguir ya)... ' "$seg" >&3
            read -rsn1 -t 1 _TECLA <&3 && break || true
        done
        printf '\n\n' >&3
        exec 3>&-
    fi
    log "Modo elegido: RDP (forzado: arranque BIOS/Legacy)"
elif [[ -r /dev/tty && -w /dev/tty ]] && ( : </dev/tty ) 2>/dev/null; then
    exec 3<>/dev/tty
    printf '\n  ┌─────────────────────────────────────────────┐\n' >&3
    printf   '  │  Elige modo:                                │\n' >&3
    [[ -n "$LINEA_AULA" ]] && printf "$LINEA_AULA" >&3
    printf   "$LINEA_I" >&3
    printf   "$LINEA_R" >&3
    printf   '  └─────────────────────────────────────────────┘\n' >&3
    for (( seg=ESPERA_MODO; seg>0; seg-- )); do
        printf '\r  Pulsa I o R — %s en %2d s... ' "$TXT_DEFECTO" "$seg" >&3
        TECLA=""
        read -rsn1 -t 1 TECLA <&3 || true
        case "$TECLA" in
            [Ii]) MODO="Instalacion"; break ;;
            [Rr]) MODO="RDP"; break ;;
        esac
    done
    printf '\n\n' >&3
    exec 3>&-
    # Confirmación visible de la tecla pulsada (solo I/R salen del bucle antes
    # de tiempo, así que TECLA solo vale I/R si se pulsó una de ellas).
    case "$TECLA" in
        [Rr]) echo "  Pulsado R -> Entrando en modo RDP" ;;
        [Ii]) echo "  Pulsado I -> Procediendo a instalar" ;;
    esac
    log "Modo elegido: ${MODO}$([[ $seg -eq 0 ]] && echo ' (por defecto, sin respuesta)')"
else
    log "Sin terminal para preguntar: modo por defecto ${MODO}."
fi

# ─────────────── Modo RDP: parte rápida YA ─────
# Remmina viene en el Live: la copia de 1b-ModoRDP.sh de la ISO lo configura,
# lo lanza y bloquea la administración sin esperar a la red ni a GitHub. Lo
# lento (SSH, desinstalar…) lo hace al final 1c-ModoRDPresto.sh.
# Lanza 1d-ModoRDPusuario.sh en segundo plano (habla por /dev/tty) y, desde
# ese momento, la salida de 0b (y de lo que lance: 1c) va SOLO al log, para no
# mezclarse con la pregunta. Al salir (bien o con err) 0b espera a 1d: si no,
# el wrapper abriría un bash que competiría con 1d por el terminal.
lanza_1d() {   # $1 = ruta de 1d-ModoRDPusuario.sh
    log "Pidiendo el usuario del dominio (${1}). El resto sigue por detrás: ${LOG0B}"
    bash "$1" </dev/null >>"$LOG0B" 2>&1 &
    PID_1D=$!
    trap '[[ -n "$PID_1D" ]] && wait "$PID_1D" 2>/dev/null; true' EXIT
    exec >>"$LOG0B" 2>&1
}
if [[ "$MODO" == "RDP" ]]; then
    if [[ -f "$RDP_EMBEBIDO" ]]; then
        log "Configurando Remmina y bloqueando la administración (${RDP_EMBEBIDO})..."
        bash "$RDP_EMBEBIDO" </dev/null || warn "1b-ModoRDP.sh terminó con error ($?)."
        if [[ -f "$RDP_USUARIO_EMBEBIDO" ]]; then
            lanza_1d "$RDP_USUARIO_EMBEBIDO"
        else
            warn "La ISO no trae ${RDP_USUARIO_EMBEBIDO}: se usará el del repo tras clonarlo."
        fi
    else
        warn "La ISO no trae ${RDP_EMBEBIDO}: se usará el del repo tras clonarlo."
        RDP_RAPIDO_PENDIENTE=1
    fi
fi

# ─────────────── Red: esperar DHCP ─────
log "Comprobando conectividad..."
for i in $(seq 1 12); do
    if ping -c1 -W2 github.com &>/dev/null; then
        log "Red disponible."
        break
    fi
    warn "Sin red, reintento ${i}/12..."
    sleep 5
done
if ! ping -c1 -W2 github.com &>/dev/null; then
    # Modo RDP: no hace falta GitHub; se usa la copia de 1b-ModoRDP.sh de la ISO.
    [[ "$MODO" == "RDP" ]] || err "No hay conexión a Internet. Abortando."
    warn "Sin acceso a GitHub: modo RDP con la copia embebida en la ISO (${RDP_EMBEBIDO})."
    REPO_OK=0
fi

# ─────────────── Hora correcta (zona + NTP) ─────
# En el Live CD (sobre todo en VMware con host Windows) el reloj suele aparecer
# 2 h adelantado: el RTC lleva hora local de Madrid pero Linux lo interpreta
# como UTC y le suma el desfase de la zona. Con red disponible, fijamos la zona
# Europe/Madrid y forzamos sincronización NTP (servidores por defecto de
# systemd-timesyncd) para que la hora —y por tanto los timestamps de logs y de
# los ficheros que crean los scripts siguientes— sean correctos.
log "Fijando zona horaria Europe/Madrid y sincronizando hora por NTP..."
timedatectl set-timezone Europe/Madrid 2>/dev/null \
    || warn "No se pudo fijar la zona horaria con timedatectl."
# Servidores NTP por defecto (NTP= vacío → FallbackNTP de timesyncd).
timedatectl set-ntp true 2>/dev/null || true
systemctl restart systemd-timesyncd 2>/dev/null || true
# Esperar a que NTP confirme sincronización (máx ~30 s) antes de continuar.
for i in $(seq 1 15); do
    [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]] && break
    sleep 2
done
if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == "yes" ]]; then
    log "Hora sincronizada por NTP: $(date)"
else
    # Fallback HTTP: en las aulas el UDP 123 (NTP) suele estar filtrado, pero el
    # TCP 443 (HTTPS) no — el clonado del repo de más abajo va por ahí. Leemos la
    # hora de la cabecera «Date:» de una petición HTTPS: viene en GMT, así que
    # `date -s` la interpreta y la convierte sola a Europe/Madrid (zona ya fijada).
    # Con `set -euo pipefail` cada pipeline lleva `|| true` para que un grep sin
    # coincidencia no aborte el script.
    warn "NTP no confirmó sincronización (¿UDP 123 bloqueado?); intento por HTTP..."
    HORA_HTTP=""
    for url in https://www.google.com https://github.com https://www.cloudflare.com; do
        if command -v curl >/dev/null 2>&1; then
            HORA_HTTP="$(curl -sI --max-time 10 "$url" 2>/dev/null \
                | grep -i '^[[:space:]]*date:' | head -n1 \
                | sed -E 's/^[[:space:]]*[Dd]ate:[[:space:]]*//; s/\r$//' || true)"
        else
            HORA_HTTP="$(wget -SqO /dev/null --timeout=10 "$url" 2>&1 \
                | grep -i '^[[:space:]]*date:' | head -n1 \
                | sed -E 's/^[[:space:]]*[Dd]ate:[[:space:]]*//; s/\r$//' || true)"
        fi
        if [[ -n "$HORA_HTTP" ]] && date -s "$HORA_HTTP" >/dev/null 2>&1; then
            hwclock --systohc 2>/dev/null || true
            log "Hora sincronizada por HTTP ($url): $(date)"
            break
        fi
        HORA_HTTP=""
    done
    [[ -n "$HORA_HTTP" ]] || warn "Tampoco se pudo sincronizar por HTTP; se continúa con: $(date)"
fi

# ─────────────── git ───────────────────




# update-initramfs tarda 2-4 min reconstruyendo el initramfs del kernel.
# En un live CD no sirve para nada; lo sustituimos por un no-op antes de
# llamar a apt para que dpkg no lo ejecute al procesar los triggers pendientes.
mkdir -p /usr/local/sbin
ln -sf /bin/true /usr/local/sbin/update-initramfs
export PATH="/usr/local/sbin:$PATH"
# Los scripts postinst del kernel llaman a /usr/sbin/update-initramfs con ruta
# absoluta, ignorando el PATH. Hay que enmascarar también el binario real.
ln -sf /bin/true /usr/sbin/update-initramfs
log "update-initramfs enmascarado (no-op en entorno live)."

log "Desactivamos actualización de man-db"
rm -f /var/lib/man-db/auto-update
# Ejecuta un paso de preparación del repo. En Instalación un fallo aborta
# (set -e, como siempre); en RDP solo avisa y se pasa a la copia de la ISO.
paso_repo() {
    if [[ "$MODO" == "RDP" ]]; then
        "$@" || { warn "Falló: $* — se usará la copia de la ISO."; REPO_OK=0; }
    else
        "$@"
    fi
}

if [[ $REPO_OK -eq 1 ]]; then
    log "Actualizando lista de paquetes..."
    # </dev/null: con stdin = terminal y stdout = tee, apt-get puede quedar
    # DETENIDO (estado 'T') al restaurar el tty tras dpkg (bug 2026-09-25).
    paso_repo env DEBIAN_FRONTEND=noninteractive apt-get update -q </dev/null
fi
if [[ $REPO_OK -eq 1 ]]; then
    if command -v git >/dev/null 2>&1; then
        log "git ya viene en la ISO (0a-CreaISO.sh): $(git --version 2>/dev/null)"
    else
        log "git no está en la ISO: instalando por red..."
        paso_repo env DEBIAN_FRONTEND=noninteractive apt-get install git -y </dev/null
        log "git instalado: $(git --version 2>/dev/null || echo 'no encontrado')"
    fi
fi

# ─────────────── SSH del Live (solo Instalación) ───
# Acceso remoto para diagnosticar la instalación (antes lo hacía
# iac-iesmhp-run.sh ANTES de preguntar el modo, y retrasaba la pregunta). En
# RDP no: la contraseña del usuario es aleatoria y el SSH lo pone 1c (root con clave).
if [[ "$MODO" == "Instalacion" ]]; then
    log "Instalando openssh-server en el Live..."
    env DEBIAN_FRONTEND=noninteractive apt-get install -y -q openssh-server </dev/null \
        || warn "No se pudo instalar openssh-server."
    echo "ubuntu:ubuntu" | chpasswd || warn "No se pudo poner la contraseña a ubuntu."
    IP_LIVE="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
    log "SSH: ssh ubuntu@${IP_LIVE:-<sin IP>}  (contraseña: ubuntu)"
fi

# ─────────────── Clonar repo ───────────
if [[ $REPO_OK -eq 1 ]]; then
    if [[ -d "${DESTDIR}/.git" ]]; then
        warn "El repositorio ya existe en ${DESTDIR}. Actualizando..."
        paso_repo git -C "${DESTDIR}" pull --ff-only
        log "Repo actualizado: $(git -C "${DESTDIR}" log -1 --oneline 2>/dev/null || echo 'sin commits')"
    else
        log "Clonando ${GITREPO} → ${DESTDIR} ..."
        paso_repo git clone "${GITREPO}" "${DESTDIR}"
        log "Repo clonado: $(git -C "${DESTDIR}" log -1 --oneline 2>/dev/null || echo 'sin commits')"
    fi
fi

# ─────────────── Cargar variables comunes ──
# El repo ya está clonado: a partir de aquí comun.sh es la única fuente de
# verdad. Obtenemos de ahí la ruta del script de instalación (SCRIPT_LIVECD)
# en vez de codificar a fuego la versión (26.04) y la ruta.
VERSIONUBUNTU="$(grep VERSION_ID /etc/os-release 2>/dev/null | cut -d'"' -f2 || true)"
COMUN="${DESTDIR}/Ubuntu/ISO/${VERSIONUBUNTU:-26.04}/comun.sh"
if [[ -f "$COMUN" ]]; then
    # shellcheck disable=SC1090
    source "$COMUN"
    SCRIPT_INSTALL="$SCRIPT_LIVECD"
    [[ "$MODO" == "RDP" ]] && SCRIPT_INSTALL="${SCRIPT_MODORDP_RESTO:-$(dirname "$SCRIPT_LIVECD")/1c-ModoRDPresto.sh}"
    log "comun.sh cargado — modo $MODO — SCRIPT_INSTALL=$SCRIPT_INSTALL"
else
    # Fallback si comun.sh no estuviera (repo antiguo): ruta directa.
    SCRIPT_INSTALL="${DESTDIR}/Ubuntu/ISO/${VERSIONUBUNTU:-26.04}/1-SetupLiveCD.sh"
    [[ "$MODO" == "RDP" ]] && SCRIPT_INSTALL="${DESTDIR}/Ubuntu/ISO/${VERSIONUBUNTU:-26.04}/1c-ModoRDPresto.sh"
    warn "comun.sh no encontrado en $COMUN — usando ruta directa $SCRIPT_INSTALL"
fi

# Modo RDP: si la ISO no traía 1b, la parte rápida se hace ahora con la del repo.
if [[ "$MODO" == "RDP" && $RDP_RAPIDO_PENDIENTE -eq 1 ]]; then
    RDP_RAPIDO_REPO="$(dirname "$SCRIPT_INSTALL")/1b-ModoRDP.sh"
    if [[ $REPO_OK -eq 1 && -f "$RDP_RAPIDO_REPO" ]]; then
        log "Configurando Remmina (${RDP_RAPIDO_REPO})..."
        bash "$RDP_RAPIDO_REPO" </dev/null || warn "1b-ModoRDP.sh terminó con error."
    else
        warn "No hay 1b-ModoRDP.sh ni en la ISO ni en el repo: Remmina sin configurar."
    fi
fi

# Modo RDP con una ISO sin 1d: el del repo, ya clonado.
if [[ "$MODO" == "RDP" && -z "$PID_1D" ]]; then
    RDP_USUARIO_REPO="$(dirname "$SCRIPT_INSTALL")/1d-ModoRDPusuario.sh"
    if [[ $REPO_OK -eq 1 && -f "$RDP_USUARIO_REPO" ]]; then
        lanza_1d "$RDP_USUARIO_REPO"
    else
        warn "No hay 1d-ModoRDPusuario.sh: Remmina queda con la conexión genérica."
    fi
fi

# Modo RDP sin repo (sin GitHub o clonado fallido) o con un repo que aún no
# trae 1c-ModoRDPresto.sh: se usa la copia que 0a-CreaISO.sh mete en la ISO.
if [[ "$MODO" == "RDP" ]] && { [[ $REPO_OK -eq 0 ]] || [[ ! -f "$SCRIPT_INSTALL" ]]; }; then
    [[ -f "$RDP_RESTO_EMBEBIDO" ]] || err "No hay 1c-ModoRDPresto.sh ni en el repo ni en la ISO (${RDP_RESTO_EMBEBIDO})."
    SCRIPT_INSTALL="$RDP_RESTO_EMBEBIDO"
    warn "Resto del modo RDP con la copia de la ISO: $SCRIPT_INSTALL"
fi

# ─────────────── Modo RDP: capturas al NAS (1e) ANTES de limpiar (1c) ──
# Lo primero que corre por detrás tras clonar GitHub: registra la actividad del
# examen en el NAS en cuanto 1d valide al usuario. En segundo plano (setsid,
# fuera del terminal). Del repo recién clonado o, sin él, la copia de la ISO.
if [[ "$MODO" == "RDP" ]]; then
    RDP_CAPTURAS="$(dirname "$SCRIPT_INSTALL")/1e-ModoRDPcapturas.sh"
    [[ -f "$RDP_CAPTURAS" ]] || RDP_CAPTURAS="${SCRIPT_MODORDP_CAPTURAS:-$RDP_CAPTURAS_EMBEBIDO}"
    [[ -f "$RDP_CAPTURAS" ]] || RDP_CAPTURAS="$RDP_CAPTURAS_EMBEBIDO"
    if [[ -f "$RDP_CAPTURAS" ]]; then
        log "Lanzando el registro de actividad del examen (${RDP_CAPTURAS})..."
        setsid bash "$RDP_CAPTURAS" </dev/null >/dev/null 2>&1 &
    else
        warn "No se encuentra 1e-ModoRDPcapturas.sh: sin registro de actividad."
    fi
fi

# ─────────────── Verificar script ──────
[[ -f "${SCRIPT_INSTALL}" ]] \
    || err "No se encontró el script de instalación: ${SCRIPT_INSTALL}"

chmod +x "${SCRIPT_INSTALL}"

# ─────────────── Lanzar instalación ────


log "=== 0b-Github.sh (vs$VERSIONSCRIPT) finalizado: $(date) — lanzando ${SCRIPT_INSTALL} ==="
bash "${SCRIPT_INSTALL}" </dev/null


# echo "1. Ver qué procesos están corriendo en ese momento:"
# ps axf | grep -E "(apt|dpkg|git|iac|bash)" --color=never
# echo "2. Ver en qué función de kernel está bloqueado dpkg (el más útil):"
# cat /proc/$(pgrep -f dpkg | head -1)/wchan 2>/dev/null

# echo "3. Comprobar si hay locks de apt/dpkg activos:"
# ls -la /var/lib/dpkg/lock* /var/lib/apt/lists/lock* 2>/dev/null
# fuser /var/lib/dpkg/lock /var/lib/apt/lists/lock 2>/dev/null

# echo "4. Ver si systemd está haciendo algo:"
# systemctl status --no-pager | head -20
# journalctl -n 30 --no-pager

# echo "5. Ver los triggers dpkg pendientes:"
# ls /var/lib/dpkg/triggers/