#!/bin/bash
# =============================================================================
# remoto-recoge.sh — Se ejecuta EN el equipo del aula, no en la VM de control.
#
# recoge.sh lo manda por la entrada estándar de SSH:
#     ssh root@<equipo> nice -n 19 ionice -c2 -n7 bash -s -- <desde> <ids...> < remoto-recoge.sh
#
# SOLO LECTURA: no escribe nada en el disco del equipo (ni ficheros temporales).
# Todo sale por stdout en secciones:
#     @@IAC <nombre>
#     <contenido en base64, una sola línea>
#     ...
#     @@IAC FIN            <- si falta, la recogida se da por incompleta
#
# Argumentos:
#   $1     desde: epoch (s, UTC) desde el que leer el journal; vacío o 0 = todo.
#   $2...  identificadores del journal (SYSLOG_IDENTIFIER, -t) que se recogen.
# =============================================================================
export LC_ALL=C TZ=UTC
DESDE="${1:-0}"
shift
IDS=("$@")

seccion() {   # seccion <nombre> <comando...>: ejecuta el comando y lo emite en base64
    local nombre="$1"
    shift
    echo "@@IAC $nombre"
    "$@" 2>/dev/null | base64 -w0
    echo
}

meta() {
    echo "version_remoto=1"
    echo "hostname=$(hostname)"
    echo "epoch_remoto=$(date +%s)"
    echo "fecha_remota=$(date -Is)"
    echo "boot_id=$(tr -d '-' < /proc/sys/kernel/random/boot_id)"
    echo "uptime_s=$(cut -d' ' -f1 /proc/uptime)"
    echo "arranque=$(uptime -s)"
    echo "desde_pedido=$DESDE"
    echo "systemd=$(systemctl --version | head -n1)"
}

journal() {
    local args=(-o json --no-pager
        --output-fields=MESSAGE,SYSLOG_IDENTIFIER,SYSLOG_PID,_PID,_COMM)
    local i
    for i in "${IDS[@]}"; do args+=(-t "$i"); done
    [[ "$DESDE" =~ ^[0-9]+$ && "$DESDE" -gt 0 ]] && args+=(--since "@$DESDE")
    journalctl "${args[@]}" | gzip -6 -c
}

arranques_json() { journalctl --list-boots -o json --no-pager; }
arranques_txt()  { journalctl --list-boots --no-pager; }
wtmp()           { [[ -r /var/log/wtmp ]] && gzip -6 -c /var/log/wtmp; }

ahora() {
    echo "### date"
    date -Is
    echo "### uptime"
    uptime
    echo "### loginctl list-sessions"
    loginctl list-sessions --no-legend
    local s
    for s in $(loginctl list-sessions --no-legend | awk '{print $1}'); do
        echo "### loginctl show-session $s"
        loginctl show-session "$s" -p Id -p Name -p Type -p Class -p Remote -p RemoteHost \
            -p TTY -p Seat -p State -p Timestamp
    done
    echo "### ss (22 y 3389 establecidas)"
    ss -Htn state established '( sport = :22 or sport = :3389 )'
}

seccion meta              meta
seccion journal.json.gz   journal
seccion boots.json        arranques_json
seccion boots.txt         arranques_txt
seccion wtmp.gz           wtmp
seccion ahora.txt         ahora
echo "@@IAC FIN"
