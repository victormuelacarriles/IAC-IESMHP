#!/bin/bash
# 4-Temporizadores.sh — Instala y activa las unidades systemd del monitor y el logrotate.
#   iac-monitor-recoge@.service   recoge.sh --pasada %i (oneshot, como root)
#   iac-monitor-11.timer  11:00   recogida ordinaria (solo encendidos)
#   iac-monitor-18.timer  18:00   recogida ordinaria (solo encendidos)
#   iac-monitor-05.timer  05:10   recuperación (WoL + apagado de lo que encienda). A las 05:10 y
#                                 no a las 05:00 para no pisarse con ApagaEquiposSinConexion.sh
#                                 (cron 01,03,05,07,21,23 h).
#   iac-monitor-purga.timer       domingos 04:30: purga.sh (retención)
# Unidades en /etc/systemd/system (se regeneran en cada ejecución con la ruta actual del repo).
# Sin dependencias gráficas: After=network-online.target (regla headless del proyecto).
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"
U=/etc/systemd/system

cat > "$U/iac-monitor-recoge@.service" <<UNIT
[Unit]
Description=IAC-IESMHP Monitor: recogida de conexiones de las aulas (pasada %i)
Documentation=file://$MON_RAIZ/CLAUDE.md
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash $MON_SCRIPTS/recoge.sh --pasada %i
TimeoutStartSec=2h
Nice=10
UNIT

cat > "$U/iac-monitor-purga.service" <<UNIT
[Unit]
Description=IAC-IESMHP Monitor: purga de datos antiguos (retención)
Documentation=file://$MON_RAIZ/CLAUDE.md

[Service]
Type=oneshot
ExecStart=/bin/bash $MON_SCRIPTS/purga.sh
UNIT

timer() {   # timer <nombre> <OnCalendar> <unidad> <descripción>
    cat > "$U/iac-monitor-$1.timer" <<UNIT
[Unit]
Description=IAC-IESMHP Monitor: $4

[Timer]
OnCalendar=$2
Unit=$3
AccuracySec=1min
Persistent=false

[Install]
WantedBy=timers.target
UNIT
}
timer 11    '*-*-* 11:00:00' iac-monitor-recoge@11.service 'recogida de las 11:00 (solo encendidos)'
timer 18    '*-*-* 18:00:00' iac-monitor-recoge@18.service 'recogida de las 18:00 (solo encendidos)'
timer 05    '*-*-* 05:10:00' iac-monitor-recoge@05.service 'recuperación de las 05:10 (WoL de los no leídos)'
timer purga 'Sun *-*-* 04:30:00' iac-monitor-purga.service 'purga semanal de datos antiguos'

systemctl daemon-reload
for t in 11 18 05 purga; do systemctl enable --now "iac-monitor-$t.timer" >/dev/null 2>&1 \
    && echo "[OK] iac-monitor-$t.timer" || { echo "[ERR] iac-monitor-$t.timer"; exit 1; }; done

cat > /etc/logrotate.d/iac-monitor <<ROT
$MON_LOGS/*.log {
    weekly
    rotate 12
    compress
    delaycompress
    missingok
    notifempty
    create 0640 root $MON_GRUPO
}
ROT
echo "[OK] /etc/logrotate.d/iac-monitor"
systemctl list-timers 'iac-monitor-*' --no-pager | head -n 6
