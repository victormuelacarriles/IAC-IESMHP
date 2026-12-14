#!/bin/bash
# =============================================================================
# ConfiguraMonitor.sh — Deja la VM de control (controlubuntu, 10.0.32.252) lista como
# monitorizadora de conexiones de SMRD e IABD. Lanza en orden los pasos numerados:
#
#   1-Paquetes.sh          python3, python3-openpyxl, wakeonlan, ssh, gzip...
#   2-CarpetasYConfig.sh   grupo iac-monitor, /srv/conexiones (2750), /etc/IAC-IESMHP/monitor.conf
#   3-AccesoSSH.sh         clave SSH de root, known_hosts propio y si la clave está en Autorizados.txt
#   4-Temporizadores.sh    timers systemd 11:00, 18:00, 05:10 y purga semanal + logrotate
#   5-Comprueba.sh         resumen de lo instalado (no conecta con ningún equipo)
#
# Idempotente: se puede repetir tras un "git pull" para reinstalar unidades/ajustes.
# NO conecta con ningún equipo del aula. Para probar el acceso: PruebaAcceso.sh.
#
#   sudo bash ConfiguraMonitor.sh [--usuario <profesor>] [--sin-temporizadores]
#      --usuario U            añade al usuario U al grupo de lectura iac-monitor
#      --sin-temporizadores   instala todo menos los timers (para probar a mano primero)
# Log: /var/log/IAC-IESMHP/Monitor/ConfiguraMonitor.log
# =============================================================================
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"

[[ "${1:-}" =~ ^(-h|--help|-\?|--ayuda)$ ]] && { sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
[[ $EUID -eq 0 ]] || { echo "[ERR] Ejecutar como root: sudo bash $0" >&2; exit 1; }

USUARIO=""; SIN_TIMERS=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --usuario) USUARIO="${2:-}"; shift 2 ;;
        --sin-temporizadores) SIN_TIMERS=1; shift ;;
        *) echo "[ERR] Opción desconocida: $1" >&2; exit 1 ;;
    esac
done

mkdir -p "$MON_LOGS"
exec </dev/null
exec > >(tee -a "$MON_LOGS/ConfiguraMonitor.log") 2>&1
mon_log "===== ConfiguraMonitor.sh — monitor v$MON_VERSION en $(hostname) ====="
mon_log "Repo: $MON_REPO"

ERRORES=0
paso() {
    local s="$1"; shift
    mon_log "----- $s -----"
    if bash "$DIR/$s" "$@"; then mon_log "[OK] $s"; else mon_log "[ERR] $s"; ERRORES=$((ERRORES + 1)); fi
}
paso 1-Paquetes.sh
paso 2-CarpetasYConfig.sh "$USUARIO"
paso 3-AccesoSSH.sh
if [[ $SIN_TIMERS == 0 ]]; then paso 4-Temporizadores.sh; else mon_log "Temporizadores NO instalados (--sin-temporizadores)"; fi
paso 5-Comprueba.sh
mon_log "===== Fin: $ERRORES paso(s) con error ====="
[[ $ERRORES -eq 0 ]]
