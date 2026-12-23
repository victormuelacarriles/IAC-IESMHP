#!/usr/bin/env bash
# =============================================================================
#  1b-ModoRDP.sh  —  PARTE RÁPIDA del modo RDP
#  Modo "RDP" del Live CD: convierte el Live en un CLIENTE LIGERO (no instala
#  nada en disco). Lo lanza 0b-Github.sh nada más pulsar «R» (copia de la ISO,
#  /iac-iesmhp/, sin esperar a la red ni a GitHub), o 1-SetupLiveCD.sh si se
#  pulsa «R» en la 2ª pregunta (justo antes de borrar).
#  Solo hace lo que es rápido y no necesita red. Después, A LA VEZ:
#    - 1d-ModoRDPusuario.sh pregunta el usuario del dominio y abre Remmina
#      con SU equipo (v2.1: Remmina ya no se abre aquí);
#    - por detrás, sin salida en el terminal, red, clonado y 1c-ModoRDPresto.sh
#      (SSH, desinstalar LibreOffice y navegadores).
#
#  Pasos (en este orden):
#    0. (v2.5) Impide abrir otras aplicaciones hasta que 1d valide al usuario
#       (extensión iac-bloqueo@iesmhp.local + FICHERO_BLOQUEO_MODORDP).
#    1. Comprueba Remmina + plugin RDP (vienen en el Live de 26.04; solo si
#       faltasen se intenta instalar, y eso sí necesita red).
#    2. Configura Remmina para el usuario del Live (ubuntu):
#         - teclado ESPAÑOL (0x040A) en TODAS las conexiones RDP (remmina.pref)
#         - sin agrupar pestañas (Apariencia → Tab grouping = None)
#         - UNA conexión «10.0.32.X-CAMBIAME!» con destino 10.0.32.X (la X se
#           deja LITERAL: el alumno pone el último octeto de su equipo),
#           usuario ubuntu / contraseña ubuntu, a pantalla completa.
#    3. (v2.1) Ya no lanza Remmina: lo abre 1d-ModoRDPusuario.sh.
#    4. Bloquea la administración del equipo al usuario del Live (si luego se
#       identifica un profesor, 1d se la devuelve sin contraseña):
#         - contraseña ALEATORIA (guardada solo en /root, 600; no se muestra)
#         - fuera del grupo sudo, sin el NOPASSWD de casper, sin credenciales
#           sudo en caché, root bloqueado y regla polkit que niega instalar
#           (PackageKit, snapd, pkexec, unidades systemd, cuentas).
#         - las claves de Autorizados.txt van a /root/.ssh/authorized_keys para
#           que el profesor siga entrando por SSH (como root, con clave).
#         - sin bloqueo de pantalla (con la contraseña aleatoria no se podría
#           desbloquear).
#
#  Ubicación: se usa la copia del repo (/opt/IAC-IESMHP/...) o, si no se pudo
#  clonar, la que 0a-CreaISO.sh mete en la ISO en /iac-iesmhp/ (junto con
#  comun.sh y Autorizados.txt). Debe funcionar desde las dos.
#
#  Sin preguntas: stdin = /dev/null. Log: /var/log/IAC-IESMHP/Ubuntu/1b-ModoRDP.sh.log
#  Debe ejecutarse como root (lo llama 0b-Github.sh, que ya corre con sudo).
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="2.6-20261223"   # 2.6: ssh root@IP con clave vuelve a funcionar (passwd -l lo impedía); 2.5: sin otras aplicaciones hasta identificarse; 2.4: Remmina sin agrupar pestañas (tab_mode=3); 1.1: una sola conexión, 10.0.32.X; 2.0: solo la parte rápida (el resto, 1c-ModoRDPresto.sh); 2.1: no lanza Remmina (lo hace 1d); 2.2: escritorio sin iconos (incluido el del instalador); 2.3: claves de Autorizados.txt también para el usuario del Live (ssh ubuntu@IP)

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
# 0. Sin otras aplicaciones hasta que alguien se identifique
# ═════════════════════════════════════════════════════════════════════════════
# La extensión viene en la ISO (GNOME Shell solo ve las que existían al arrancar)
# y actúa mientras exista el fichero. Si no se logra activar, se quita el fichero.
FICHERO_BLOQUEO_MODORDP="${FICHERO_BLOQUEO_MODORDP:-/run/iac-modordp-bloqueo}"
EXT_BLOQUEO="iac-bloqueo@iesmhp.local"
activa_bloqueo() {
    local i
    ( umask 022; : > "$FICHERO_BLOQUEO_MODORDP" )
    como_usuario gsettings set org.gnome.shell disable-extension-version-validation true 2>/dev/null || true
    for i in 1 2 3 4 5 6 7 8; do
        como_usuario gnome-extensions enable "$EXT_BLOQUEO" 2>/dev/null || true
        sleep 1
        if como_usuario env LC_ALL=C gnome-extensions info "$EXT_BLOQUEO" 2>/dev/null | grep -q 'State: ACTIVE'; then
            return 0
        fi
    done
    rm -f "$FICHERO_BLOQUEO_MODORDP"
    return 1
}
if [[ $HAY_SESION -eq 1 ]]; then
    if activa_bloqueo; then
        log "Aplicaciones bloqueadas hasta que se identifique un usuario."
    else
        warn "No se pudo activar $EXT_BLOQUEO: se podrán abrir aplicaciones antes de identificarse."
    fi
fi

# ═════════════════════════════════════════════════════════════════════════════
# 1. Remmina
# ═════════════════════════════════════════════════════════════════════════════
if dpkg -s remmina remmina-plugin-rdp >/dev/null 2>&1; then
    log "Remmina ya está instalado: $(dpkg-query -W -f='${Version}' remmina)"
else
    warn "El Live no trae Remmina: se instala (necesita red, puede tardar)..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q remmina remmina-plugin-rdp </dev/null \
        || err "No se pudo instalar Remmina."
fi

# ═════════════════════════════════════════════════════════════════════════════
# 2. Configuración de Remmina
# ═════════════════════════════════════════════════════════════════════════════
log "Configurando Remmina (teclado español, conexión ${RDP_SERVIDOR})..."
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
# Preferencias → Apariencia → «Tab grouping» = None: cada conexión en su propia
# ventana (0 = por grupo, 1 = por protocolo, 3 = None en Remmina 1.4.43).
pon_clave "$PREF" remmina_pref tab_mode              3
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
# 3. Remmina NO se lanza aquí (v2.1): lo abre 1d-ModoRDPusuario.sh cuando el
#    alumno se identifica (o con la conexión genérica si no hay terminal).
# ═════════════════════════════════════════════════════════════════════════════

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
# Sin acceso a root por contraseña: «*» no coincide con ninguna. No vale
# `passwd -l`: deja la cuenta «locked» y el sshd del Live (sin UsePAM) la rechaza
# aunque la clave de Autorizados.txt sea correcta.
usermod -p '*' root || true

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

# 4d. Acceso de mantenimiento por SSH con clave: claves de Autorizados.txt para
#     root Y para el usuario del Live. Como la contraseña de $USUARIO_LIVE es
#     aleatoria (4a), sin esto no se podría entrar como él (solo root); con ello
#     el profesorado entra con `ssh ${USUARIO_LIVE}@IP` para diagnosticar la
#     sesión gráfica (la de root no sirve para hablar con GNOME del usuario).
#     Sin repo clonado (copia embebida en la ISO, /iac-iesmhp/) se usa la que
#     0a-CreaISO.sh dejó junto a este script.
if [[ ! -s "$FICHERO_AUTORIZADOS" && -s "$_DIR/Autorizados.txt" ]]; then
    FICHERO_AUTORIZADOS="$_DIR/Autorizados.txt"
fi
# Instala las claves (sin comentarios ni líneas vacías) en el authorized_keys de
# un usuario: $1 = usuario, $2 = su .ssh. Deduplica y deja permisos correctos.
instala_claves() {
    local usr="$1" dir="$2"
    install -d -m 700 -o "$usr" -g "$usr" "$dir"
    grep -vE '^[[:space:]]*(#|$)' "$FICHERO_AUTORIZADOS" >> "$dir/authorized_keys"
    sort -u -o "$dir/authorized_keys" "$dir/authorized_keys"
    chmod 600 "$dir/authorized_keys"
    chown "$usr":"$usr" "$dir/authorized_keys"
}
if [[ -s "$FICHERO_AUTORIZADOS" ]]; then
    instala_claves root /root/.ssh
    log "  claves de Autorizados.txt añadidas a /root/.ssh/authorized_keys (ssh root@IP)."
    if [[ -n "$HOME_LIVE" && -d "$HOME_LIVE" ]]; then
        instala_claves "$USUARIO_LIVE" "$HOME_LIVE/.ssh"
        log "  claves de Autorizados.txt añadidas a $HOME_LIVE/.ssh/authorized_keys (ssh ${USUARIO_LIVE}@IP)."
    else
        warn "  No se encontró el home de $USUARIO_LIVE ($HOME_LIVE): solo acceso como root por SSH."
    fi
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

# 4f. Escritorio sin iconos (incluido «Instalar Ubuntu»). Se borran los ficheros
#     de ~/Desktop y se ocultan los iconos automáticos de la extensión DING
#     (home, papelera, unidades). El alumno solo usa Remmina.
log "Dejando el escritorio sin iconos..."
if [[ -d "${HOME_LIVE}/Desktop" ]]; then
    find "${HOME_LIVE}/Desktop" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
fi
if [[ $HAY_SESION -eq 1 ]]; then
    for k in show-home show-trash show-network-volumes show-volumes; do
        como_usuario gsettings set org.gnome.shell.extensions.ding "$k" false 2>/dev/null || true
    done
fi

log "=== 1b-ModoRDP.sh finalizado: $(date) ==="
exit 0
