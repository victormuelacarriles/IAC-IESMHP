#!/bin/bash
# =============================================================================
# purga.sh — Retención de los datos recogidos (protección de datos, ver ../CLAUDE.md §datos).
#   1. Borra las recogidas (bruto/<EQ>/<fecha>_*) de hace más de MON_DIAS_CONSERVACION días
#      y los informes Excel igual de antiguos.
#   2. Ahorra espacio con wtmp: cada recogida trae una copia COMPLETA de /var/log/wtmp. Pasados
#      7 días, solo se conserva la copia de la última recogida de cada mes por equipo
#      (procesa.py une los registros de todas las copias, así que no se pierde nada salvo
#      que un equipo se reinstale a mitad de mes).
#   3. Recorta estado/pasadas.csv al mismo plazo.
# Lo lanza el temporizador semanal iac-monitor-purga.timer. Sin preguntas.
#   purga.sh [--simula]     --simula: solo dice lo que borraría
# =============================================================================
set -u
# shellcheck source=comun-monitor.sh
source "$(dirname "$(readlink -f "$0")")/comun-monitor.sh"
SIMULA=0; [[ "${1:-}" == --simula ]] && SIMULA=1
[[ "${1:-}" =~ ^(-h|--help|-\?|--ayuda)$ ]] && { sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
mkdir -p "$MON_LOGS"
exec > >(tee -a "$MON_LOGS/purga.log") 2>&1
borra() { if [[ $SIMULA == 1 ]]; then echo "  (simula) borraría $1"; else rm -rf -- "$1"; fi; }

mon_log "===== purga.sh (conservación $MON_DIAS_CONSERVACION días, simula=$SIMULA) ====="
LIMITE=$(date -d "-$MON_DIAS_CONSERVACION days" +%Y-%m-%d)
SIETE=$(date -d "-7 days" +%Y-%m-%d)
n_rec=0; n_wtmp=0
for dir_eq in "$MON_DATOS"/bruto/*/; do
    [[ -d "$dir_eq" ]] || continue
    declare -A ultima_mes=()
    # recogidas en orden; la última de cada mes (AAAA-MM) se queda su wtmp
    while IFS= read -r d; do
        f=$(basename "$d"); fecha=${f:0:10}; ultima_mes[${f:0:7}]="$f"
        if [[ "$fecha" < "$LIMITE" ]]; then borra "$d"; n_rec=$((n_rec + 1)); fi
    done < <(find "$dir_eq" -mindepth 1 -maxdepth 1 -type d | sort)
    while IFS= read -r w; do
        f=$(basename "$(dirname "$w")"); fecha=${f:0:10}
        [[ ! "$fecha" < "$SIETE" ]] && continue
        [[ "${ultima_mes[${f:0:7}]:-}" == "$f" ]] && continue
        borra "$w"; n_wtmp=$((n_wtmp + 1))
    done < <(find "$dir_eq" -mindepth 2 -maxdepth 2 -name wtmp.gz 2>/dev/null | sort)
    unset ultima_mes
done
while IFS= read -r x; do
    f=$(basename "$x"); fecha=${f#Conexiones_aulas_}; fecha=${fecha:0:10}
    [[ "$fecha" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$fecha" < "$LIMITE" ]] && borra "$x"
done < <(find "$MON_DATOS/informes" -maxdepth 1 -name 'Conexiones_aulas_20*.xlsx' 2>/dev/null)
PAS="$MON_DATOS/estado/pasadas.csv"
if [[ -s "$PAS" && $SIMULA == 0 ]]; then
    awk -F, -v l="$LIMITE" 'NR == 1 || substr($1, 1, 10) >= l' "$PAS" > "$PAS.nuevo" && mv "$PAS.nuevo" "$PAS"
fi
find "$MON_DATOS/bruto" -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null
mon_log "Recogidas borradas: $n_rec; copias de wtmp borradas: $n_wtmp; ocupación: $(du -sh "$MON_DATOS" 2>/dev/null | cut -f1)"
