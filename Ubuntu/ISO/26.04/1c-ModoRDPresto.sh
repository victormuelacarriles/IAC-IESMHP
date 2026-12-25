#!/usr/bin/env bash
# =============================================================================
#  1c-ModoRDPresto.sh  —  RESTO (parte lenta) del modo RDP
#  Se ejecuta DESPUÉS de 1b-ModoRDP.sh (Remmina configurado y administración
#  bloqueada) y POR DETRÁS, a la vez que 1d-ModoRDPusuario.sh pregunta el
#  usuario del dominio en el terminal: su salida va solo al log. Lo lanza:
#    - 0b-Github.sh, tras la red y el clonado (versión del repo recién
#      descargada; si no se pudo clonar, la copia de la ISO en /iac-iesmhp/);
#    - 1-SetupLiveCD.sh, si se pulsa «R» en la 2ª pregunta.
#
#  Pasos:
#    0. (v1.6) Sustituye las claves SSH que 1b tomó de la ISO por las de
#       Autorizados.txt de GitHub: una ISO antigua admite así una clave nueva y deja
#       de admitir una retirada.
#    1. Instala y arranca openssh-server: mantenimiento por `ssh root@IP` con
#       las claves de Autorizados.txt (las puso 1b en /root/.ssh/authorized_keys).
#       (v1.5) Si el equipo es una máquina virtual de VMware, instala las VMware
#       Tools (open-vm-tools-desktop), sea profesor o alumno.
#    2. (v1.3) Espera a que 1d identifique al usuario. Si es PROFESOR (tipo «P»
#       en EnciendeAlumno.py), o si nadie llega a identificarse, no desinstala
#       nada y termina.
#    3. Desinstala LibreOffice y los navegadores (deb y snap).
#    (v1.2) Ya no lanza 1d-ModoRDPusuario.sh ni hace `apt-get autoremove`:
#    ahora corre mientras el alumno usa Remmina, y autoremove podría llevarse
#    Remmina o parte de la sesión (sobran tras quitar los metapaquetes).
#
#  Sin preguntas: stdin = /dev/null. Ningún fallo es fatal (el alumno ya está
#  usando Remmina): solo se avisa. Log: /var/log/IAC-IESMHP/Ubuntu/1c-ModoRDPresto.sh.log
#  Debe ejecutarse como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.6-20261225"   # 1.6: claves SSH de Autorizados.txt de GitHub, no las de la ISO; 1.5: en una VM de VMware instala las VMware Tools; 1.4: con un profesor reactiva snapd, para que funcione Firefox; 1.3: no desinstala nada hasta que 1d identifica al usuario, ni si es profesor; 1.1: paso 3, usuario del dominio; 1.2: 1d lo lanzan 0b/1 a la vez que esto; sin autoremove

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"
# Valor por defecto por si se carga un comun.sh antiguo (copia de la ISO).
FICHERO_SESION_MODORDP="${FICHERO_SESION_MODORDP:-/run/iac-modordp/sesion}"
FICHERO_BLOQUEO_MODORDP="${FICHERO_BLOQUEO_MODORDP:-/run/iac-modordp-bloqueo}"

LOG1C="${RAIZLOG}/1c-ModoRDPresto.sh.log"
mkdir -p "$RAIZLOG"
exec > >(tee -a "$LOG1C") 2>&1

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log()  { echo -e "${GREEN}[rdp-resto][+]${NC} $*"; }
warn() { echo -e "${YELLOW}[rdp-resto][!]${NC} $*"; }
err()  { echo -e "${RED}[rdp-resto][✗]${NC} $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || err "Hay que ejecutarlo como root."

log "=== 1c-ModoRDPresto.sh (vs$VERSIONSCRIPT) iniciado: $(date) ==="
export DEBIAN_FRONTEND=noninteractive
USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"

# ═════════════════════════════════════════════════════════════════════════════
# 0. Claves SSH autorizadas: las de GitHub, no las del día en que se hizo la ISO
# ═════════════════════════════════════════════════════════════════════════════
# Las del repo recién clonado o, si no se pudo clonar, descargadas. Sustituyen a las
# que puso 1b, menos la del profesor que haya añadido 1g (acaba en « iac-profesor»).
claves_github() {   # sin comentarios ni líneas vacías
    { cat "$FICHERO_AUTORIZADOS" 2>/dev/null \
        || curl -fsS --max-time 20 "${GITRAW}/Autorizados.txt" \
        || wget -q --timeout=20 --tries=1 -O - "${GITRAW}/Autorizados.txt"; } \
        | tr -d '\r' | grep -vE '^[[:space:]]*(#|$)'
}
# $1 = usuario, $2 = su .ssh. Lo hace el propio usuario: el alumno podría haber puesto
# ahí un enlace a otro sitio. mv: sshd nunca lee el fichero a medias.
pone_claves() {
    # shellcheck disable=SC2016
    timeout 20 runuser -u "$1" -- sh -c '
        umask 077; mkdir -p "$1" && cd "$1" || exit 1
        exec 8< . && flock -w 5 8        # 1g cambia el mismo fichero
        { cat; grep -s " iac-profesor\$" authorized_keys; } > .autorizadas.nuevas
        mv -f .autorizadas.nuevas authorized_keys' sh "$2" <<<"$CLAVES"
}
actualiza_claves() {
    local numero home_live
    CLAVES="$(claves_github)"
    numero="$(ssh-keygen -l -f - <<<"$CLAVES" 2>/dev/null | wc -l)"
    if (( numero == 0 )); then
        warn "Sin claves válidas de GitHub: siguen las de la ISO."
        return 1
    fi
    pone_claves root /root/.ssh || warn "No se pudieron cambiar las claves SSH de root."
    home_live="$(getent passwd "$USUARIO_LIVE" | cut -d: -f6)"
    pone_claves "$USUARIO_LIVE" "$home_live/.ssh" || warn "No se pudieron cambiar las claves SSH de ${USUARIO_LIVE}."
    log "Claves SSH de GitHub: ${numero} (root y ${USUARIO_LIVE})."
}
actualiza_claves; CLAVES_OK=$?

# ═════════════════════════════════════════════════════════════════════════════
# 1. SSH para el mantenimiento (root con clave)
# ═════════════════════════════════════════════════════════════════════════════
if dpkg -s openssh-server >/dev/null 2>&1; then
    log "openssh-server ya está instalado."
else
    log "Instalando openssh-server..."
    if ! apt-get install -y -q openssh-server </dev/null; then
        # 0b-Github.sh hace apt-get update solo si llegó a GitHub: reintento con update.
        warn "Falló; reintento tras apt-get update..."
        apt-get update -q </dev/null || true
        apt-get install -y -q openssh-server </dev/null \
            || warn "No se pudo instalar openssh-server (¿sin red?): no habrá acceso por SSH."
    fi
fi
if dpkg -s openssh-server >/dev/null 2>&1; then
    systemctl enable --now ssh.socket 2>/dev/null || systemctl enable --now ssh 2>/dev/null || true
    IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    log "SSH activo: ssh root@${IP:-<sin IP>}  (solo con las claves de Autorizados.txt)"
fi

# ═════════════════════════════════════════════════════════════════════════════
# 1b. VMware Tools, solo si es una máquina virtual de VMware
# ═════════════════════════════════════════════════════════════════════════════
# Antes de esperar al usuario: valen igual para profesor y alumno.
instala_vmware_tools() {
    local apt=(apt-get -y -q -o DPkg::Lock::Timeout=600 --no-install-recommends)   # sin el servidor Xorg: la sesión es Wayland
    if ! dpkg -s open-vm-tools-desktop >/dev/null 2>&1; then
        log "Máquina virtual de VMware: instalando las VMware Tools..."
        if ! "${apt[@]}" install open-vm-tools-desktop </dev/null; then
            warn "Falló; reintento tras apt-get update..."
            apt-get -q -o DPkg::Lock::Timeout=600 update </dev/null || true
            "${apt[@]}" install open-vm-tools-desktop </dev/null \
                || { warn "No se pudieron instalar las VMware Tools (¿sin red?)."; return; }
        fi
    fi
    # El servicio arranca antes de que esté el paquete -desktop: se reinicia para
    # que cargue sus complementos (ajuste de la resolución).
    systemctl restart open-vm-tools.service || warn "El servicio open-vm-tools no arranca."
    log "VMware Tools en marcha."
}
# La parte de usuario (portapapeles) se abre al iniciar sesión, y esta ya lo está.
# Solo con el usuario identificado: antes la cierra la extensión iac-bloqueo.
abre_vmware_usuario() {
    dpkg -s open-vm-tools-desktop >/dev/null 2>&1 || return 0
    pgrep -u "$USUARIO_LIVE" -f 'vmtoolsd -n vmusr' >/dev/null && return 0
    # 1d anota al usuario un poco antes de quitar el bloqueo.
    local i; for (( i=0; i<30; i++ )); do [[ -e "$FICHERO_BLOQUEO_MODORDP" ]] || break; sleep 1; done
    # forking: vmware-user deja un proceso hijo y termina; si no, systemd lo cerraría.
    timeout 20 systemd-run --user -M "${USUARIO_LIVE}@" --collect --quiet \
        --unit=iac-vmware-user -p Type=forking /usr/bin/vmware-user \
        && log "VMware Tools: portapapeles compartido en marcha." \
        || warn "No se pudo abrir la parte de usuario de las VMware Tools (portapapeles)."
}
VIRTUAL="$(systemd-detect-virt --vm 2>/dev/null)"
[[ "$VIRTUAL" == "vmware" ]] && instala_vmware_tools

# ═════════════════════════════════════════════════════════════════════════════
# 2. ¿Quién usa el equipo? A un profesor no se le desinstala nada
# ═════════════════════════════════════════════════════════════════════════════
# 1d escribe FICHERO_SESION_MODORDP al validar al usuario. Se espera solo
# mientras 1d siga vivo: si termina sin identificar a nadie (sin terminal o
# terminal cerrado) no se desinstala nada; las aplicaciones siguen bloqueadas.
# El SSH ya está activo (paso 1), así que esperar no deja el equipo sin acceso.
espera_sesion() {
    local sin_1d=0
    while [[ ! -s "$FICHERO_SESION_MODORDP" ]]; do
        if pgrep -f '1d-ModoRDPusuario\.sh' >/dev/null; then
            sin_1d=0
        elif (( ++sin_1d >= 3 )); then
            return 1
        fi
        sleep 2
    done
}
# Al terminal del modo RDP (y al log): la salida normal de 1c solo va al log.
avisa_terminal() {
    log "$*"
    { printf '%b\n' "${GREEN}[rdp-resto][+]${NC} $*" > /dev/tty; } 2>/dev/null || true
}
# Firefox es un snap y 0a-CreaISO.sh enmascara snapd para que el Live arranque
# rápido: sin él, Firefox se queda esperando y no abre. Se reactiva solo con un
# profesor. El instalador de Ubuntu espera a snapd desde el arranque (servicio de
# usuario ubuntu-desktop-installer) y se abriría solo: antes se para y se anula.
activa_snapd() {
    log "Reactivando snapd (Firefox)..."
    systemctl --global mask ubuntu-desktop-installer.service 2>&1
    timeout 20 systemctl --user -M "${USUARIO_LIVE}@" stop ubuntu-desktop-installer.service 2>&1
    systemctl unmask snapd.service snapd.socket snapd.seeded.service 2>&1
    systemctl start snapd.socket snapd.service 2>&1
    if timeout 300 snap wait system seed.loaded; then
        timeout 60 snap stop --disable ubuntu-desktop-bootstrap 2>&1 || true
        avisa_terminal "Firefox ya se puede abrir."
    else
        avisa_terminal "Firefox no estará disponible: snapd no ha arrancado (ver ${LOG1C})."
    fi
}
log "Esperando a saber quién usa el equipo antes de desinstalar..."
if espera_sesion; then
    USUARIO_SESION="$(sed -n 's/^usuario=//p' "$FICHERO_SESION_MODORDP" | head -n1)"
    (( CLAVES_OK == 0 )) || actualiza_claves   # ya hay red: se ha validado en el dominio
    [[ "$VIRTUAL" == "vmware" ]] && abre_vmware_usuario
    if grep -qx 'tipo=P' "$FICHERO_SESION_MODORDP"; then
        log "${USUARIO_SESION} es PROFESOR: no se desinstala nada."
        activa_snapd
        log "=== 1c-ModoRDPresto.sh finalizado: $(date) ==="
        exit 0
    fi
    log "Usuario ${USUARIO_SESION}: alumno."
elif [[ -f /iac-iesmhp/1d-ModoRDPusuario.sh ]] \
        && ! grep -q FICHERO_SESION_MODORDP /iac-iesmhp/1d-ModoRDPusuario.sh; then
    # ISO anterior a 1d v1.5: identifica al usuario, pero no lo deja escrito.
    warn "ISO antigua: no se sabe si es profesor o alumno. Se desinstala como antes."
else
    warn "1d ha terminado sin identificar a nadie: no se desinstala nada."
    log "=== 1c-ModoRDPresto.sh finalizado: $(date) ==="
    exit 0
fi

# ═════════════════════════════════════════════════════════════════════════════
# 3. Desinstalar LibreOffice y navegadores
# ═════════════════════════════════════════════════════════════════════════════
log "Desinstalando LibreOffice y navegadores..."
PATRONES_PAQ='^(libreoffice.*|firefox.*|chromium.*|google-chrome.*|microsoft-edge.*|brave-browser.*|epiphany-browser|falkon|konqueror|midori|opera.*|vivaldi.*)$'
mapfile -t PAQS < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null \
                    | awk '$1 ~ /^ii/ {print $2}' | grep -E "$PATRONES_PAQ" || true)
if (( ${#PAQS[@]} )); then
    log "  ${#PAQS[@]} paquetes: ${PAQS[*]}"
    apt-get purge -y -q "${PAQS[@]}" </dev/null || warn "apt-get purge devolvió error."
    # Sin autoremove: el alumno ya está usando Remmina (ver cabecera).
else
    log "  No hay paquetes deb de LibreOffice ni navegadores."
fi

# Navegadores en snap. En el Live snapd está enmascarado (0a-CreaISO.sh), así
# que `snap remove` solo se intenta si snapd responde; si no, se quitan los
# lanzadores para que no aparezcan ni se puedan abrir.
for s in firefox chromium brave opera vivaldi libreoffice; do
    if systemctl is-active --quiet snapd.service 2>/dev/null && snap list "$s" >/dev/null 2>&1; then
        snap remove --purge "$s" </dev/null && log "  snap $s eliminado." || warn "No se pudo eliminar el snap $s."
    fi
    rm -f "/snap/bin/${s}" /var/lib/snapd/desktop/applications/${s}_*.desktop 2>/dev/null || true
done
rm -f /usr/share/applications/libreoffice*.desktop /usr/share/applications/firefox*.desktop 2>/dev/null || true

log "=== 1c-ModoRDPresto.sh finalizado: $(date) ==="
exit 0
