#!/usr/bin/env bash
# =============================================================================
#  1c-ModoRDPresto.sh  —  RESTO (parte lenta) del modo RDP
#  Se ejecuta DESPUÉS de 1b-ModoRDP.sh, cuando Remmina ya está configurado,
#  lanzado y la administración bloqueada. Lo lanza:
#    - 0b-Github.sh, tras la red y el clonado (versión del repo recién
#      descargada; si no se pudo clonar, la copia de la ISO en /iac-iesmhp/);
#    - 1-SetupLiveCD.sh, si se pulsa «R» en la 2ª pregunta.
#
#  Pasos:
#    1. Instala y arranca openssh-server: mantenimiento por `ssh root@IP` con
#       las claves de Autorizados.txt (las puso 1b en /root/.ssh/authorized_keys).
#    2. Desinstala LibreOffice y los navegadores (deb y snap).
#    3. Lanza 1d-ModoRDPusuario.sh: pregunta en el terminal el usuario del
#       dominio, lo valida contra el AD y apunta Remmina a SU equipo. Va el
#       último a propósito: si nadie contesta, la espera no bloquea nada.
#
#  Sin preguntas propias: stdin = /dev/null (la del paso 3 va por /dev/tty). Ningún fallo es fatal (el alumno ya está
#  usando Remmina): solo se avisa. Log: /var/log/IAC-IESMHP/Ubuntu/1c-ModoRDPresto.sh.log
#  Debe ejecutarse como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.1-20261214"   # 1.1: paso 3, usuario del dominio (1d-ModoRDPusuario.sh)

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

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
# 2. Desinstalar LibreOffice y navegadores
# ═════════════════════════════════════════════════════════════════════════════
log "Desinstalando LibreOffice y navegadores..."
PATRONES_PAQ='^(libreoffice.*|firefox.*|chromium.*|google-chrome.*|microsoft-edge.*|brave-browser.*|epiphany-browser|falkon|konqueror|midori|opera.*|vivaldi.*)$'
mapfile -t PAQS < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null \
                    | awk '$1 ~ /^ii/ {print $2}' | grep -E "$PATRONES_PAQ" || true)
if (( ${#PAQS[@]} )); then
    log "  ${#PAQS[@]} paquetes: ${PAQS[*]}"
    apt-get purge -y -q "${PAQS[@]}" </dev/null || warn "apt-get purge devolvió error."
    apt-get autoremove --purge -y -q </dev/null || true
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

# ═════════════════════════════════════════════════════════════════════════════
# 3. Usuario del dominio → Remmina apuntando a su equipo (1d-ModoRDPusuario.sh)
#    El último: pregunta por /dev/tty y repite hasta que el usuario sea válido;
#    sin nadie delante se queda esperando, pero ya no queda nada por hacer.
# ═════════════════════════════════════════════════════════════════════════════
SCRIPT_USUARIO=""
for s in "${SCRIPT_MODORDP_USUARIO:-}" "$_DIR/1d-ModoRDPusuario.sh" "/iac-iesmhp/1d-ModoRDPusuario.sh"; do
    if [[ -n "$s" && -f "$s" ]]; then SCRIPT_USUARIO="$s"; break; fi
done
if [[ -n "$SCRIPT_USUARIO" ]]; then
    log "Pidiendo el usuario del dominio ($SCRIPT_USUARIO)..."
    bash "$SCRIPT_USUARIO" </dev/null || warn "1d-ModoRDPusuario.sh terminó con error ($?)."
else
    warn "No se encuentra 1d-ModoRDPusuario.sh: Remmina queda con la conexión genérica."
fi

log "=== 1c-ModoRDPresto.sh finalizado: $(date) ==="
exit 0
