#!/bin/bash
# 5-Comprueba.sh — Comprueba la instalación del monitor SIN conectar con ningún equipo.
# Termina con el número de errores como código de salida (0 = todo bien).
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"
E=0; W=0
ok()   { echo "[OK]   $*"; }
err()  { echo "[ERR]  $*"; E=$((E + 1)); }
warn() { echo "[WARN] $*"; W=$((W + 1)); }

for c in python3 ssh wakeonlan ping gzip flock timeout base64; do
    command -v "$c" >/dev/null && ok "comando $c" || err "falta el comando $c"
done
"$MON_PYTHON" -c 'import openpyxl' 2>/dev/null && ok "python3-openpyxl" || err "falta python3-openpyxl"
[[ -r "$MON_MACS" ]] && ok "macs.csv: $MON_MACS" || err "no se lee $MON_MACS"
n=$("$MON_PYTHON" "$MON_SCRIPTS/moncomun.py" inventario 2>/dev/null | wc -l)
(( n > 0 )) && ok "inventario: $n equipos ($MON_AULAS)" || err "inventario vacío"
nu=$("$MON_PYTHON" "$MON_SCRIPTS/moncomun.py" usuarios 2>/dev/null | wc -l)
(( nu > 0 )) && ok "usuarios: $nu de $MON_ENCIENDE_ALUMNO" || warn "sin usuarios ($MON_ENCIENDE_ALUMNO): el informe saldrá sin nombres"
[[ -d "$MON_DATOS" && "$(stat -c %a "$MON_DATOS")" == 2750 ]] && ok "datos $MON_DATOS (2750 root:$(stat -c %G "$MON_DATOS"))" \
    || err "$MON_DATOS no existe o no tiene permisos 2750 (2-CarpetasYConfig.sh)"
[[ -n "$MON_CLAVE_SSH" && -r "$MON_CLAVE_SSH" ]] && ok "clave SSH $MON_CLAVE_SSH" || err "sin clave SSH (3-AccesoSSH.sh)"
for t in 11 18 05 purga; do
    systemctl is-enabled "iac-monitor-$t.timer" >/dev/null 2>&1 && ok "timer iac-monitor-$t" || warn "timer iac-monitor-$t no activo"
done
for s in "$MON_SCRIPTS"/*.sh; do bash -n "$s" || err "sintaxis de $s"; done
for s in "$MON_SCRIPTS"/*.py; do "$MON_PYTHON" -m py_compile "$s" 2>/dev/null || err "sintaxis de $s"; done
rm -rf "$MON_SCRIPTS/__pycache__"

# Pregunta abierta de la especificación: ¿dónde está el cron del apagado programado?
cron=$(grep -ls ApagaEquiposSinConexion /var/spool/cron/crontabs/* /etc/crontab /etc/cron.d/* 2>/dev/null)
if [[ -n "$cron" ]]; then
    ok "apagado programado (ApagaEquiposSinConexion.sh) en ESTA VM: $cron"
    grep -h ApagaEquiposSinConexion $cron | grep -v '^\s*#' | sed 's/^/         /'
else
    warn "ApagaEquiposSinConexion.sh no está en ningún cron de esta VM (¿sigue en 10.0.32.119?)"
fi
echo "Resumen: $E error(es), $W aviso(s)."
exit "$E"
