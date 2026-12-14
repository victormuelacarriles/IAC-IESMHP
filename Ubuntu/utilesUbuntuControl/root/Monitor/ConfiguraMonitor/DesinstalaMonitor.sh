#!/bin/bash
# =============================================================================
# DesinstalaMonitor.sh — Para y quita los temporizadores/unidades y el logrotate del monitor.
# Los DATOS ($MON_DATOS) y los ajustes ($MON_CONF) se conservan, salvo con --borra-datos.
#   sudo bash DesinstalaMonitor.sh [--borra-datos]
# =============================================================================
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"
[[ "${1:-}" =~ ^(-h|--help|-\?|--ayuda)$ ]] && { sed -n '3,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
[[ $EUID -eq 0 ]] || { echo "[ERR] Ejecutar como root" >&2; exit 1; }
for t in 11 18 05 purga; do systemctl disable --now "iac-monitor-$t.timer" 2>/dev/null; done
rm -f /etc/systemd/system/iac-monitor-{11,18,05,purga}.timer /etc/systemd/system/iac-monitor-recoge@.service \
      /etc/systemd/system/iac-monitor-purga.service /etc/logrotate.d/iac-monitor
systemctl daemon-reload
echo "Temporizadores y unidades del monitor eliminados."
if [[ "${1:-}" == --borra-datos ]]; then
    rm -rf -- "$MON_DATOS" "$MON_CONF"
    echo "Borrados $MON_DATOS y $MON_CONF (datos personales recogidos)."
else
    echo "Se conservan $MON_DATOS y $MON_CONF (bórralos con --borra-datos)."
fi
