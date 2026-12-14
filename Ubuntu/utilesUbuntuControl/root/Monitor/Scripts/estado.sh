#!/bin/bash
# =============================================================================
# estado.sh — Vista rápida (por SSH, sin abrir el Excel) del sistema de monitorización:
# temporizadores, última pasada y, por equipo, última lectura OK y último resultado.
#   estado.sh [EQUIPO]     con un equipo: sus últimas 15 pasadas
# =============================================================================
set -u
# shellcheck source=comun-monitor.sh
source "$(dirname "$(readlink -f "$0")")/comun-monitor.sh"
[[ "${1:-}" =~ ^(-h|--help|-\?|--ayuda)$ ]] && { sed -n '3,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
PAS="$MON_DATOS/estado/pasadas.csv"
if [[ -n "${1:-}" ]]; then
    eq="${1^^}"
    echo "Últimas pasadas de $eq:"
    grep -F ",$eq," "$PAS" 2>/dev/null | tail -n 15 | column -t -s,
    echo; echo "Recogidas guardadas:"; ls -1 "$MON_DATOS/bruto/$eq" 2>/dev/null | tail -n 10
    exit 0
fi
echo "== Temporizadores =="
systemctl list-timers 'iac-monitor-*' --all --no-pager 2>/dev/null | head -n 8
echo
echo "== Por equipo (última lectura OK / último resultado) =="
printf '%-9s %-17s %-17s %s\n' EQUIPO "ULTIMA_OK" "ULTIMA_PASADA" RESULTADO
while IFS=, read -r eq _resto; do
    ok=$(cat "$MON_DATOS/estado/equipos/$eq.ultima_ok" 2>/dev/null)
    ult=$(grep -F ",$eq," "$PAS" 2>/dev/null | grep -v omitido_reciente | tail -n1)
    printf '%-9s %-17s %-17s %s\n' "$eq" "${ok:+$(date -d "@$ok" '+%d/%m/%Y %H:%M')}" \
        "$(cut -d, -f1 <<< "$ult" | cut -c1-16)" "$(cut -d, -f5,9 <<< "$ult" | tr ',' ' ')"
done < "$MON_DATOS/inventario.csv"
echo
echo "Informe: $MON_DATOS/informes/Conexiones_aulas_ultimo.xlsx"
echo "Log:     $MON_LOGS/recoge.log"
