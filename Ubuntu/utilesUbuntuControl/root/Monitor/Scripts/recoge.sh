#!/bin/bash
# =============================================================================
# recoge.sh — Recoge los registros de acceso (RDP, SSH, local gráfico y local
# texto) de los equipos de SMRD e IABD y regenera los CSV y el Excel.
# Se ejecuta en la VM de control (controlubuntu) como root. Ver ../CLAUDE.md.
#
#   recoge.sh --pasada 11|18      recogida ordinaria: SOLO equipos encendidos.
#                                 No enciende ni apaga nada.
#   recoge.sh --pasada 05         recuperación: despierta por WoL los equipos que
#                                 llevan MON_HORAS_RECUPERACION h sin leerse, los
#                                 lee y apaga SOLO los que ha encendido ella (si
#                                 nadie se ha conectado).
#   recoge.sh                     (= --pasada manual) como 11/18, a mano.
#
# Opciones:
#   --equipos SMRD-03,IABD-01     solo esos equipos
#   --sin-apagar                  en la pasada 05, no apagar lo que se encienda
#   --sin-informe                 no regenerar CSV/Excel al terminar
#   --completo                    pedir el journal ENTERO (no solo lo nuevo); procesa.py
#                                 quita lo repetido. Tras cambiar MON_IDENTIFICADORES.
#   --solo-informe                no recoger: solo regenerar CSV/Excel
#   --paralelo N                  equipos a la vez (por defecto MON_PARALELO)
#   -h | --help | -? | --ayuda    esta ayuda
#
# Sin preguntas (headless). Log: $MON_LOGS/recoge.log. Código de salida 0 aunque
# haya equipos apagados; 1 solo si falla algo del propio sistema.
# =============================================================================
set -u
# shellcheck source=comun-monitor.sh
source "$(dirname "$(readlink -f "$0")")/comun-monitor.sh"

ayuda() { sed -n '3,28p' "$(readlink -f "$0")" | sed 's/^# \{0,1\}//'; }

PASADA="manual"; FILTRO=""; SIN_APAGAR=0; SIN_INFORME=0; SOLO_INFORME=0; COMPLETO=0
PARALELO="$MON_PARALELO"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --pasada)       PASADA="${2:-}"; shift 2 ;;
        --equipos)      FILTRO="${2:-}"; shift 2 ;;
        --sin-apagar)   SIN_APAGAR=1; shift ;;
        --sin-informe)  SIN_INFORME=1; shift ;;
        --solo-informe) SOLO_INFORME=1; shift ;;
        --completo)     COMPLETO=1; shift ;;
        --paralelo)     PARALELO="${2:-}"; shift 2 ;;
        -h|--help|-\?|--ayuda) ayuda; exit 0 ;;
        *) echo "[ERR] Opción desconocida: $1" >&2; ayuda >&2; exit 1 ;;
    esac
done
case "$PASADA" in 11|18|05|manual) ;; *) echo "[ERR] --pasada debe ser 11, 18, 05 o manual" >&2; exit 1 ;; esac
[[ "$PARALELO" =~ ^[1-9][0-9]*$ ]] || { echo "[ERR] --paralelo debe ser un número" >&2; exit 1; }

if [[ $EUID -ne 0 && "${MON_SIN_ROOT:-0}" != 1 ]]; then
    echo "[ERR] Ejecutar como root (usa la clave SSH de root y escribe en $MON_DATOS)" >&2
    exit 1
fi

# --- Preparación: carpetas, log, bloqueo -------------------------------------
umask 027
mkdir -p "$MON_LOGS" "$MON_DATOS"/{bruto,procesado,informes,estado/equipos,tmp}
LOG="$MON_LOGS/recoge.log"
exec </dev/null
exec > >(tee -a "$LOG") 2>&1

exec 9>"$MON_LOCK"
if ! flock -w 1800 9; then
    mon_log "[ERR] Otra recogida lleva más de 30 min en marcha ($MON_LOCK). Salgo."
    exit 1
fi

INICIO=$(date +%s)
SELLO=$(date +%Y-%m-%d_%H%M)
mon_log "===== recoge.sh v$MON_VERSION — pasada $PASADA ($(hostname)) ====="

informe() {
    mon_log "Procesando datos (procesa.py)..."
    if ! "$MON_PYTHON" "$MON_SCRIPTS/procesa.py"; then
        mon_log "[ERR] procesa.py ha fallado"; return 1
    fi
    mon_log "Generando Excel (informe.py)..."
    if ! "$MON_PYTHON" "$MON_SCRIPTS/informe.py"; then
        mon_log "[ERR] informe.py ha fallado"; return 1
    fi
}

if [[ $SOLO_INFORME == 1 ]]; then
    informe; rc=$?
    mon_log "===== fin ($(( $(date +%s) - INICIO )) s) ====="
    exit $rc
fi

# --- Inventario (macs.csv) -----------------------------------------------------
INV="$MON_DATOS/inventario.csv"
if ! "$MON_PYTHON" "$MON_SCRIPTS/moncomun.py" inventario > "$INV.nuevo" || [[ ! -s "$INV.nuevo" ]]; then
    mon_log "[ERR] No se pudo generar el inventario desde $MON_MACS"
    rm -f "$INV.nuevo"; exit 1
fi
mv "$INV.nuevo" "$INV"

# --- SSH ---------------------------------------------------------------------
touch "$MON_KNOWN_HOSTS"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout="$MON_SSH_TIMEOUT_CONEXION"
          -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$MON_KNOWN_HOSTS"
          -o ServerAliveInterval=15 -o ServerAliveCountMax=4 -o LogLevel=ERROR)
[[ -n "$MON_CLAVE_SSH" ]] && SSH_OPTS+=(-i "$MON_CLAVE_SSH" -o IdentitiesOnly=yes)

responde() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/22" 2>/dev/null; }

# Fichero de estado por equipo: estado/equipos/<EQ>.<clave>
lee_estado()     { cat "$MON_DATOS/estado/equipos/$1.$2" 2>/dev/null || echo "${3:-}"; }
escribe_estado() { echo "$3" > "$MON_DATOS/estado/equipos/$1.$2"; }

# Separa la salida de remoto-recoge.sh (@@IAC nombre / base64) en ficheros
separa_secciones() {   # separa_secciones <flujo> <carpeta>
    awk -v d="$2" '
        /^@@IAC / { n = $2; if (n == "FIN") fin = 1; next }
        n != ""   { f = d "/" n ".b64"; print > f; close(f); n = "" }
        END       { exit fin ? 0 : 3 }' "$1" || return 1
    local f
    for f in "$2"/*.b64; do
        [[ -e "$f" ]] || continue
        base64 -d < "$f" > "${f%.b64}" || return 1
        rm -f "$f"
    done
}

# Apaga un equipo que ha encendido esta pasada, solo si:
#  - su uptime confirma que arrancó DESPUÉS de nuestro WoL (no estaba ya encendido)
#  - no tiene conexiones SSH/RDP establecidas desde fuera de la VM de control
apaga_si_libre() {   # apaga_si_libre <ip> <epoch_wol>  -> imprime APAGANDO|OCUPADO|ESTABA_ENCENDIDO|ERROR
    local ip="$1" hace=$(( $(date +%s) - $2 + 30 ))
    timeout 60 ssh "${SSH_OPTS[@]}" "root@$ip" "
        up=\$(cut -d. -f1 /proc/uptime)
        if [ \"\$up\" -gt $hace ]; then echo ESTABA_ENCENDIDO; exit 0; fi
        R=\$(ss -Htn state established '( sport = :22 or sport = :3389 )' | grep -vF '$MON_IP_CONTROL')
        if [ -n \"\$R\" ]; then echo OCUPADO; else echo APAGANDO; systemctl poweroff; fi
    " 2>/dev/null || echo ERROR
}

# --- Recogida de un equipo (se lanza en paralelo) -------------------------------
# Deja una línea CSV en $RES/<EQ>.csv:
# fecha,pasada,equipo,aula,resultado,despertado,apagado,eventos,detalle
recoge_equipo() {
    local eq="$1" aula="$2" ip="$3" mac="$4" bc="$5"
    local resultado="" despertado="n" apagado="n" eventos=0 detalle="" epoch_wol=0
    local salida="$RES/$eq.csv"
    fin() { printf '%s,%s,%s,%s,%s,%s,%s,%s,"%s"\n' "$(date '+%F %T')" "$PASADA" "$eq" "$aula" \
                "$resultado" "$despertado" "$apagado" "$eventos" "${detalle//\"/\'}" > "$salida"
            mon_log "  $eq: $resultado${detalle:+ ($detalle)}"; }

    if [[ "$PASADA" == 05 ]]; then
        local ultima; ultima=$(lee_estado "$eq" ultima_ok 0)
        if (( $(date +%s) - ultima < MON_HORAS_RECUPERACION * 3600 )); then
            resultado="omitido_reciente"; detalle="leído $(date -d "@$ultima" '+%d/%m %H:%M')"; fin; return
        fi
    fi

    if ! responde "$ip"; then
        if [[ "$PASADA" != 05 ]]; then
            resultado="apagado"; fin; return
        fi
        local fallos; fallos=$(lee_estado "$eq" wol_fallos 0)
        if (( fallos >= MON_WOL_FALLOS_MAX )) && [[ "$(date +%u)" != "$MON_WOL_DIA_SEMANAL" ]]; then
            resultado="omitido_wol"; detalle="$fallos fallos de WoL seguidos: solo se reintenta el día $MON_WOL_DIA_SEMANAL"; fin; return
        fi
        epoch_wol=$(date +%s)
        wakeonlan -i "$bc" "$mac" >/dev/null 2>&1
        despertado="s"
        local t=0
        until responde "$ip"; do
            sleep 10; t=$((t + 10))
            (( t == 60 )) && wakeonlan -i "$bc" "$mac" >/dev/null 2>&1   # segundo intento
            if (( t >= MON_ESPERA_WOL )); then
                escribe_estado "$eq" wol_fallos $((fallos + 1))
                resultado="no_arranca"; detalle="WoL sin respuesta en ${MON_ESPERA_WOL}s (fallo $((fallos + 1)))"; fin; return
            fi
        done
        escribe_estado "$eq" wol_fallos 0
        sleep 15   # que termine de arrancar (journald, logind) antes de leer
    fi

    local desde=0 ultimo_remoto
    ultimo_remoto=$(lee_estado "$eq" epoch_remoto 0)
    (( ultimo_remoto > 0 && COMPLETO == 0 )) && desde=$(( ultimo_remoto - MON_SOLAPE_MIN * 60 ))

    local tmp; tmp=$(mktemp -d "$MON_DATOS/tmp/$eq.XXXXXX")
    # shellcheck disable=SC2086
    timeout "$MON_TIMEOUT_EQUIPO" ssh "${SSH_OPTS[@]}" "root@$ip" \
        nice -n 19 ionice -c2 -n7 bash -s -- "$desde" $MON_IDENTIFICADORES \
        < "$MON_SCRIPTS/remoto-recoge.sh" > "$tmp/flujo" 2> "$tmp/ssh.err"
    local rc=$?
    if [[ $rc -ne 0 ]] || ! separa_secciones "$tmp/flujo" "$tmp"; then
        resultado="error"
        if grep -qiE 'IDENTIFICATION HAS CHANGED|Host key verification failed' "$tmp/ssh.err"; then
            detalle="clave de host cambiada: ssh-keygen -f $MON_KNOWN_HOSTS -R $ip"
        elif [[ $rc -eq 124 ]]; then
            detalle="tiempo agotado (${MON_TIMEOUT_EQUIPO}s)"
        else
            detalle="rc=$rc $(tr '\n' ' ' < "$tmp/ssh.err" | cut -c1-150)"
        fi
        rm -rf "$tmp"
    else
        local meta="$tmp/meta" hn
        {
            echo "equipo=$eq"
            echo "aula=$aula"
            echo "ip=$ip"
            echo "pasada=$PASADA"
            echo "epoch_local=$(date +%s)"
            echo "fecha_local=$(date -Is)"
            echo "despertado=$despertado"
        } >> "$meta"
        mv "$meta" "$tmp/meta.txt"
        rm -f "$tmp/flujo" "$tmp/ssh.err"
        eventos=$(gzip -dc "$tmp/journal.json.gz" 2>/dev/null | wc -l)
        hn=$(sed -n 's/^hostname=//p' "$tmp/meta.txt")
        local destino="$MON_DATOS/bruto/$eq/${SELLO}_$PASADA"
        mkdir -p "$MON_DATOS/bruto/$eq"
        rm -rf "$destino"
        mv "$tmp" "$destino"
        chmod 2750 "$destino"
        escribe_estado "$eq" epoch_remoto "$(sed -n 's/^epoch_remoto=//p' "$destino/meta.txt")"
        escribe_estado "$eq" ultima_ok "$(date +%s)"
        resultado="ok"
        [[ "${hn,,}" != "${eq,,}" ]] && detalle="OJO: el equipo dice llamarse '$hn'"
    fi

    if [[ "$despertado" == s ]]; then
        if [[ $SIN_APAGAR == 1 ]]; then
            detalle="${detalle:+$detalle; }encendido y sin apagar (--sin-apagar)"
        else
            local r; r=$(apaga_si_libre "$ip" "$epoch_wol")
            case "$r" in
                APAGANDO)         apagado="s" ;;
                OCUPADO)          detalle="${detalle:+$detalle; }no se apaga: hay conexiones" ;;
                ESTABA_ENCENDIDO) detalle="${detalle:+$detalle; }no se apaga: ya estaba encendido" ;;
                *)                detalle="${detalle:+$detalle; }no se pudo apagar" ;;
            esac
        fi
    fi
    fin
}

# --- Lista de equipos --------------------------------------------------------
RES=$(mktemp -d "$MON_DATOS/tmp/pasada.XXXXXX")
declare -a LISTA=()
while IFS=, read -r eq aula ip mac bc; do
    if [[ -n "$FILTRO" ]] && [[ ",${FILTRO^^}," != *",$eq,"* ]]; then continue; fi
    LISTA+=("$eq,$aula,$ip,$mac,$bc")
done < "$INV"
if [[ ${#LISTA[@]} -eq 0 ]]; then
    mon_log "[ERR] Ningún equipo coincide con --equipos '$FILTRO'"; rm -rf "$RES"; exit 1
fi
mon_log "Equipos: ${#LISTA[@]} (paralelo $PARALELO, clave ${MON_CLAVE_SSH:-por defecto de ssh})"
[[ "$PASADA" == 05 ]] && ! command -v wakeonlan >/dev/null && mon_log "[ERR] Falta wakeonlan (apt install wakeonlan)"

for linea in "${LISTA[@]}"; do
    while (( $(jobs -rp | wc -l) >= PARALELO )); do wait -n; done
    IFS=, read -r eq aula ip mac bc <<< "$linea"
    recoge_equipo "$eq" "$aula" "$ip" "$mac" "$bc" &
done
wait

# --- Registro de la pasada --------------------------------------------------
PAS="$MON_DATOS/estado/pasadas.csv"
[[ -s "$PAS" ]] || echo "fecha,pasada,equipo,aula,resultado,despertado,apagado,eventos,detalle" > "$PAS"
cat "$RES"/*.csv >> "$PAS" 2>/dev/null
resumen=$(cut -d, -f5 "$RES"/*.csv 2>/dev/null | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}')
rm -rf "$RES"
find "$MON_DATOS/tmp" -mindepth 1 -maxdepth 1 -mmin +180 -exec rm -rf {} + 2>/dev/null
mon_log "Resultado: $resumen"

rc=0
if [[ $SIN_INFORME == 0 ]]; then informe || rc=1; fi
mon_log "===== fin pasada $PASADA ($(( $(date +%s) - INICIO )) s) ====="
exit $rc
