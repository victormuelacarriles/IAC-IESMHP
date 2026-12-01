#!/usr/bin/env bash
# =============================================================================
#  1b-ModoRDP.sh
#  Modo "RDP" del Live CD: convierte el Live en un CLIENTE LIGERO (no instala
#  nada en disco). Lo lanza 0b-Github.sh cuando, al arrancar, se pulsa «R», o
#  1-SetupLiveCD.sh si se pulsa «R» en la 2ª pregunta (justo antes de borrar).
#
#  Pasos (en este orden):
#    1. Instala Remmina + plugin RDP si el Live no lo trae.
#    2. Configura Remmina para el usuario del Live (ubuntu):
#         - teclado ESPAÑOL (0x040A) en TODAS las conexiones RDP (remmina.pref)
#         - UNA conexión «10.0.32.X-CAMBIAME!» con destino 10.0.32.X (la X se
#           deja LITERAL: el alumno pone el último octeto de su equipo),
#           usuario ubuntu / contraseña ubuntu, a pantalla completa.
#    3. Lanza Remmina en la sesión gráfica (si la hay).
#    4. Bloquea la administración del equipo al usuario del Live:
#         - contraseña ALEATORIA (guardada solo en /root, 600; no se muestra)
#         - fuera del grupo sudo, sin el NOPASSWD de casper, sin credenciales
#           sudo en caché, root bloqueado y regla polkit que niega instalar
#           (PackageKit, snapd, pkexec, unidades systemd, cuentas).
#         - las claves de Autorizados.txt van a /root/.ssh/authorized_keys para
#           que el profesor siga entrando por SSH (como root, con clave).
#         - sin bloqueo de pantalla (con la contraseña aleatoria no se podría
#           desbloquear).
#    5. Desinstala LibreOffice y los navegadores (deb y snap).
#
#  Ubicación: se usa la copia del repo (/opt/IAC-IESMHP/...) o, si no se pudo
#  clonar, la que 0a-CreaISO.sh mete en la ISO en /iac-iesmhp/ (junto con
#  comun.sh y Autorizados.txt). Debe funcionar desde las dos.
#
#  Sin preguntas: stdin = /dev/null. Log: /var/log/IAC-IESMHP/Ubuntu/1b-ModoRDP.sh.log
#  Debe ejecutarse como root (lo llama 0b-Github.sh, que ya corre con sudo).
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.1-20261201"   # 1.1: una sola conexión, 10.0.32.X

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

LOG1B="${RAIZLOG}/1b-ModoRDP.sh.log"
mkdir -p "$RAIZLOG"
exec > >(tee -a "$LOG1B") 2>&1

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log()  { echo -e "${GREEN}[rdp][+]${NC} $*"; }
warn() { echo -e "${YELLOW}[rdp][!]${NC} $*"; }
err()  { echo -e "${RED}[rdp][✗]${NC} $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || err "Hay que ejecutarlo como root."

log "=== 1b-ModoRDP.sh (vs$VERSIONSCRIPT) iniciado: $(date) ==="

# ── Datos del modo RDP ───────────────────────────────────────────────────────
# Una sola conexión. La «X» es LITERAL, a propósito: el alumno la cambia por el
# último octeto de su equipo (en el nombre y en el destino) al editarla.
RDP_SERVIDOR="10.0.32.X"
RDP_USUARIO="ubuntu"
RDP_PASSWORD="ubuntu"
RDP_TECLADO="40A"            # distribución de teclado RDP: 0x040A = español
FICHERO_PASS_LIVE="/root/IAC-ModoRDP-password-ubuntu.txt"

# Usuario del Live (casper crea «ubuntu»). SUDO_USER llega desde el wrapper.
USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"
getent passwd "$USUARIO_LIVE" >/dev/null || err "No existe el usuario del Live '$USUARIO_LIVE'."
UID_LIVE="$(id -u "$USUARIO_LIVE")"
GID_LIVE="$(id -g "$USUARIO_LIVE")"
HOME_LIVE="$(getent passwd "$USUARIO_LIVE" | cut -d: -f6)"
log "Usuario del Live: $USUARIO_LIVE (uid $UID_LIVE, home $HOME_LIVE)"

# ── Sesión gráfica del usuario (opcional: sin ella el script sigue igual) ─────
RUNDIR="/run/user/${UID_LIVE}"
HAY_SESION=0
if [[ -S "$RUNDIR/bus" ]] && loginctl list-sessions --no-legend 2>/dev/null | grep -qw "$USUARIO_LIVE"; then
    HAY_SESION=1
fi
WAYLAND_SOCK="$(cd "$RUNDIR" 2>/dev/null && ls -1 wayland-? 2>/dev/null | head -n1 || true)"
# Ejecuta un comando como el usuario del Live dentro de su sesión gráfica.
como_usuario() {
    runuser -u "$USUARIO_LIVE" -- env \
        XDG_RUNTIME_DIR="$RUNDIR" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=${RUNDIR}/bus" \
        DISPLAY=":0" ${WAYLAND_SOCK:+WAYLAND_DISPLAY="$WAYLAND_SOCK"} \
        "$@"
}
log "Sesión gráfica: $([[ $HAY_SESION -eq 1 ]] && echo "sí (${WAYLAND_SOCK:-X11})" || echo 'no — se configura igual, sin lanzar Remmina')"

# ═════════════════════════════════════════════════════════════════════════════
# 1. Remmina
# ═════════════════════════════════════════════════════════════════════════════
if dpkg -s remmina remmina-plugin-rdp >/dev/null 2>&1; then
    log "Remmina ya está instalado: $(dpkg-query -W -f='${Version}' remmina)"
else
    log "Instalando remmina + remmina-plugin-rdp..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q remmina remmina-plugin-rdp </dev/null \
        || err "No se pudo instalar Remmina."
fi

# ═════════════════════════════════════════════════════════════════════════════
# 2. Configuración de Remmina
# ═════════════════════════════════════════════════════════════════════════════
DIR_PREF="${HOME_LIVE}/.config/remmina"
DIR_CONEX="${HOME_LIVE}/.local/share/remmina"
PREF="${DIR_PREF}/remmina.pref"
for d in "${HOME_LIVE}/.config" "$DIR_PREF" "${HOME_LIVE}/.local" "${HOME_LIVE}/.local/share" "$DIR_CONEX"; do
    install -d -o "$UID_LIVE" -g "$GID_LIVE" -m 700 "$d"
done

# Fija CLAVE=VALOR dentro de [SECCION] de un fichero .ini (crea lo que falte).
pon_clave() {
    local fich="$1" secc="$2" clave="$3" valor="$4" tmp
    touch "$fich"
    tmp="$(mktemp)"
    awk -v s="[$secc]" -v k="$clave" -v v="$valor" '
        BEGIN { dentro=0; hecho=0 }
        /^\[.*\]$/ {
            if (dentro && !hecho) { print k "=" v; hecho=1 }
            dentro = ($0 == s); print; next
        }
        dentro && index($0, k "=") == 1 { if (!hecho) { print k "=" v; hecho=1 }; next }
        { print }
        END {
            if (!hecho) { if (!dentro) print s; print k "=" v }
        }' "$fich" > "$tmp" && cat "$tmp" > "$fich"
    rm -f "$tmp"
}

# Secreto con el que Remmina cifra las contraseñas: se reutiliza si ya existe.
SECRETO="$(grep -m1 '^secret=' "$PREF" 2>/dev/null | cut -d= -f2- || true)"
if [[ -z "$SECRETO" ]]; then
    SECRETO="$(head -c 32 /dev/urandom | base64 -w0)"
    pon_clave "$PREF" remmina_pref secret "$SECRETO"
fi
# Teclado español en TODAS las conexiones RDP (preferencia global de Remmina).
pon_clave "$PREF" remmina_pref rdp_keyboard_layout   "$RDP_TECLADO"
pon_clave "$PREF" remmina_pref rdp_use_client_keymap 0
pon_clave "$PREF" remmina_pref fullscreen_on_auto    true
# Sin diálogos de noticias/estadísticas en el primer arranque.
pon_clave "$PREF" remmina_info periodic_news_permitted        false
pon_clave "$PREF" remmina_info periodic_usage_stats_permitted false

# Cifrado de contraseñas de Remmina: 3DES-CBC, clave = bytes 0-23 del secreto,
# IV = bytes 24-31, texto rellenado con ceros hasta múltiplo de 8 (al menos uno),
# resultado en base64. Comprobado que coincide con `remmina --encrypt-password`.
cifra_remmina() {
    local texto="$1" hex
    hex="$(printf '%s' "$SECRETO" | base64 -d | od -An -v -tx1 | tr -d ' \n')"
    { printf '%s' "$texto"; head -c $(( 8 - ${#texto} % 8 )) /dev/zero; } \
        | openssl enc -des-ede3-cbc -K "${hex:0:48}" -iv "${hex:48:16}" -nopad \
        | base64 -w0
}
PASS_CIFRADA="$(cifra_remmina "$RDP_PASSWORD")"
[[ -n "$PASS_CIFRADA" ]] || warn "No se pudo cifrar la contraseña: Remmina la pedirá al conectar."

srv="$RDP_SERVIDOR"
f="${DIR_CONEX}/rdp_${srv//./-}.remmina"
cat > "$f" <<EOF
[remmina]
name=${srv}-CAMBIAME!
group=
protocol=RDP
server=${srv}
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
log "Conexión creada: ${srv}-CAMBIAME!  (${f})"
chown -R "$UID_LIVE:$GID_LIVE" "$DIR_PREF" "$DIR_CONEX"
chmod 600 "$PREF" "$DIR_CONEX"/*.remmina

# Teclado español también en la sesión local (para escribir en los diálogos).
localectl set-x11-keymap es 2>/dev/null || true
if [[ $HAY_SESION -eq 1 ]]; then
    como_usuario gsettings set org.gnome.desktop.input-sources sources "[('xkb', 'es')]" 2>/dev/null || true
fi

# ═════════════════════════════════════════════════════════════════════════════
# 3. Lanzar Remmina (solo si hay sesión gráfica; si no, se sigue igual)
# ═════════════════════════════════════════════════════════════════════════════
if [[ $HAY_SESION -eq 1 ]]; then
    como_usuario setsid -f remmina </dev/null >/dev/null 2>&1 \
        && log "Remmina lanzado en la sesión de $USUARIO_LIVE." \
        || warn "No se pudo lanzar Remmina."
fi

# ═════════════════════════════════════════════════════════════════════════════
# 4. Quitar al usuario del Live cualquier forma de administrar el equipo
# ═════════════════════════════════════════════════════════════════════════════
log "Bloqueando sudo/polkit para $USUARIO_LIVE..."

# 4a. Contraseña aleatoria. NO se muestra (la terminal la ve el alumno): queda
#     solo en un fichero de root.
PASS_LIVE="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-16)"
echo "${USUARIO_LIVE}:${PASS_LIVE}" | chpasswd
( umask 077; printf '%s:%s\n' "$USUARIO_LIVE" "$PASS_LIVE" > "$FICHERO_PASS_LIVE" )
unset PASS_LIVE
log "Contraseña aleatoria puesta a $USUARIO_LIVE (guardada en $FICHERO_PASS_LIVE, solo root)."

# 4b. Sin sudo: fuera de los grupos de administración y sin NOPASSWD de casper.
for g in sudo admin; do
    if id -nG "$USUARIO_LIVE" | tr ' ' '\n' | grep -qx "$g"; then
        gpasswd -d "$USUARIO_LIVE" "$g" >/dev/null && log "  $USUARIO_LIVE fuera del grupo $g"
    fi
done
for f in /etc/sudoers.d/*; do
    [[ -f "$f" ]] || continue
    if grep -qE "^[[:space:]]*(${USUARIO_LIVE}|%sudo|%admin|ALL)[[:space:]].*NOPASSWD" "$f"; then
        rm -f "$f" && log "  eliminado $f (NOPASSWD)"
    fi
done
# Credenciales de sudo en caché (la terminal del Live acaba de usar sudo).
rm -rf /run/sudo/ts/* /var/run/sudo/ts/* 2>/dev/null || true
# Sin acceso a root por contraseña.
passwd -l root >/dev/null 2>&1 || true

# 4c. polkit: el usuario del Live no puede instalar ni tocar el sistema.
#     (Fuera del grupo sudo, auth_admin pediría la contraseña de root, que está
#     bloqueada; esta regla lo niega explícitamente sin preguntar.)
mkdir -p /etc/polkit-1/rules.d
cat > /etc/polkit-1/rules.d/00-iac-modordp.rules <<EOF
// IAC-IESMHP — modo RDP: el usuario del Live no puede administrar el equipo.
polkit.addRule(function(action, subject) {
    if (subject.user != "${USUARIO_LIVE}") return;
    var id = action.id;
    if (id.indexOf("org.freedesktop.packagekit.") == 0 ||
        id.indexOf("io.snapcraft.") == 0 ||
        id.indexOf("org.freedesktop.policykit.exec") == 0 ||
        id.indexOf("com.ubuntu.pkexec") == 0 ||
        id.indexOf("org.freedesktop.systemd1.manage-unit") == 0 ||
        id.indexOf("org.freedesktop.accounts.") == 0 ||
        id.indexOf("com.ubuntu.softwareproperties") == 0 ||
        id.indexOf("org.freedesktop.Flatpak.") == 0) {
        return polkit.Result.NO;
    }
});
EOF
systemctl try-reload-or-restart polkit.service 2>/dev/null || true
log "  regla polkit /etc/polkit-1/rules.d/00-iac-modordp.rules instalada."

# 4d. Acceso de mantenimiento: claves de Autorizados.txt para root por SSH.
#     Sin repo clonado (copia embebida en la ISO, /iac-iesmhp/) se usa la que
#     0a-CreaISO.sh dejó junto a este script.
if [[ ! -s "$FICHERO_AUTORIZADOS" && -s "$_DIR/Autorizados.txt" ]]; then
    FICHERO_AUTORIZADOS="$_DIR/Autorizados.txt"
fi
if [[ -s "$FICHERO_AUTORIZADOS" ]]; then
    install -d -m 700 /root/.ssh
    grep -vE '^[[:space:]]*(#|$)' "$FICHERO_AUTORIZADOS" >> /root/.ssh/authorized_keys
    sort -u -o /root/.ssh/authorized_keys /root/.ssh/authorized_keys
    chmod 600 /root/.ssh/authorized_keys
    log "  claves de Autorizados.txt añadidas a /root/.ssh/authorized_keys (ssh root@IP)."
else
    warn "  No se encontró $FICHERO_AUTORIZADOS: solo se podrá entrar con la contraseña de $FICHERO_PASS_LIVE."
fi

# 4e. Sin bloqueo de pantalla ni suspensión (no se podría desbloquear).
if [[ $HAY_SESION -eq 1 ]]; then
    como_usuario gsettings set org.gnome.desktop.screensaver lock-enabled false 2>/dev/null || true
    como_usuario gsettings set org.gnome.desktop.session idle-delay 0 2>/dev/null || true
    como_usuario gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing' 2>/dev/null || true
    como_usuario gsettings set org.gnome.desktop.lockdown disable-lock-screen true 2>/dev/null || true
    como_usuario gsettings set org.gnome.shell favorite-apps "['org.remmina.Remmina.desktop']" 2>/dev/null || true
fi

# ═════════════════════════════════════════════════════════════════════════════
# 5. Desinstalar LibreOffice y navegadores
# ═════════════════════════════════════════════════════════════════════════════
PATRONES_PAQ='^(libreoffice.*|firefox.*|chromium.*|google-chrome.*|microsoft-edge.*|brave-browser.*|epiphany-browser|falkon|konqueror|midori|opera.*|vivaldi.*)$'
mapfile -t PAQS < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null \
                    | awk '$1 ~ /^ii/ {print $2}' | grep -E "$PATRONES_PAQ" || true)
if (( ${#PAQS[@]} )); then
    log "Desinstalando ${#PAQS[@]} paquetes: ${PAQS[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get purge -y -q "${PAQS[@]}" </dev/null \
        || warn "apt-get purge devolvió error."
    DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y -q </dev/null || true
else
    log "No hay paquetes deb de LibreOffice ni navegadores."
fi

# Navegadores en snap. En el Live snapd está enmascarado (0a-CreaISO.sh), así
# que `snap remove` solo se intenta si snapd responde; si no, se quitan los
# lanzadores para que no aparezcan ni se puedan abrir.
for s in firefox chromium brave opera vivaldi libreoffice; do
    if systemctl is-active --quiet snapd.service 2>/dev/null && snap list "$s" >/dev/null 2>&1; then
        snap remove --purge "$s" </dev/null && log "snap $s eliminado." || warn "No se pudo eliminar el snap $s."
    fi
    rm -f "/snap/bin/${s}" /var/lib/snapd/desktop/applications/${s}_*.desktop 2>/dev/null || true
done
rm -f /usr/share/applications/libreoffice*.desktop /usr/share/applications/firefox*.desktop 2>/dev/null || true

log "=== 1b-ModoRDP.sh finalizado: $(date) ==="
exit 0
