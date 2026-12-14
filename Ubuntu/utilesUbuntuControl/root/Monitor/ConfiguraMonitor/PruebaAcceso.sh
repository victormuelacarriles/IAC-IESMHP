#!/bin/bash
# =============================================================================
# PruebaAcceso.sh — Herramienta MANUAL: comprueba, equipo a equipo, si la VM entra por SSH
# como root con la clave del monitor. Solo ejecuta "true" en cada equipo encendido: no lee
# nada, no enciende ni apaga. Lo lanza el profesor tras ConfiguraMonitor.sh.
#   sudo bash PruebaAcceso.sh [--equipos SMRD-03,IABD-01]
# Resultado por equipo: OK | apagado | SIN PERMISO (clave no autorizada) | CLAVE DE HOST
# CAMBIADA | error. Las claves de host nuevas se guardan en el known_hosts del monitor.
# =============================================================================
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"
[[ "${1:-}" =~ ^(-h|--help|-\?|--ayuda)$ ]] && { sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
FILTRO=""; [[ "${1:-}" == --equipos ]] && FILTRO="${2:-}"
[[ $EUID -eq 0 ]] || { echo "[ERR] Ejecutar como root" >&2; exit 1; }
touch "$MON_KNOWN_HOSTS"
OPTS=(-o BatchMode=yes -o ConnectTimeout="$MON_SSH_TIMEOUT_CONEXION" -o StrictHostKeyChecking=accept-new
      -o UserKnownHostsFile="$MON_KNOWN_HOSTS" -o LogLevel=ERROR)
[[ -n "$MON_CLAVE_SSH" ]] && OPTS+=(-i "$MON_CLAVE_SSH" -o IdentitiesOnly=yes)
prueba() {
    local eq="$1" ip="$2" r
    if ! timeout 3 bash -c "exec 3<>/dev/tcp/$ip/22" 2>/dev/null; then printf '%-9s %-14s apagado\n' "$eq" "$ip"; return; fi
    r=$(timeout 30 ssh "${OPTS[@]}" "root@$ip" true 2>&1 </dev/null) && { printf '%-9s %-14s OK\n' "$eq" "$ip"; return; }
    case "$r" in
        *"IDENTIFICATION HAS CHANGED"*|*"verification failed"*) r="CLAVE DE HOST CAMBIADA: ssh-keygen -f $MON_KNOWN_HOSTS -R $ip" ;;
        *"Permission denied"*) r="SIN PERMISO: la clave $MON_CLAVE_SSH no está en /root/.ssh/authorized_keys del equipo" ;;
        *) r="error: $(tr '\n' ' ' <<< "$r" | cut -c1-100)" ;;
    esac
    printf '%-9s %-14s %s\n' "$eq" "$ip" "$r"
}
while IFS=, read -r eq aula ip mac bc; do
    [[ -n "$FILTRO" && ",${FILTRO^^}," != *",$eq,"* ]] && continue
    while (( $(jobs -rp | wc -l) >= MON_PARALELO )); do wait -n; done
    prueba "$eq" "$ip" &
done < <("$MON_PYTHON" "$MON_SCRIPTS/moncomun.py" inventario)
wait
