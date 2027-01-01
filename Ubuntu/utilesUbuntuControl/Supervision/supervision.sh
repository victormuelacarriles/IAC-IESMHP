#!/usr/bin/env bash
# =============================================================================
#  supervision.sh  —  el profesor ve las pantallas del aula desde su Ubuntu
#
#  Se lanza en el equipo del profesor, con su usuario normal (sin sudo). Entra por SSH
#  con su clave de siempre: la que está en Autorizados.txt. Los alumnos no hacen nada.
#
#  Uso:
#    bash supervision.sh SMRD              # toda el aula SMRD
#    bash supervision.sh SMRD AOD          # además dice quién falta de ese módulo
#    bash supervision.sh IABD
#    bash supervision.sh ESO               # solo equipos en modo RDP (Live)
#    bash supervision.sh                   # el aula en la que está este equipo
#    bash supervision.sh otros.ini         # equipos de otro inventario de Ansible
#
#  Opciones:
#    --clave FICHERO    clave SSH privada (si no, las habituales del usuario)
#    --carpeta DIR      dónde guardar las capturas (si no, Escritorio/Capturas)
#    -h | --help | --ayuda
#
#  Qué hace:
#    - Busca en la red del aula los equipos encendidos, y sigue buscando mientras dura.
#    - Ubuntu instalado, también este: avisa a cada alumno, sentado o conectado por RDP,
#      arranca la captura (una cada 5 s) y la trae. No captura a profesores.
#    - Live en modo RDP: ya captura él solo; aquí solo se traen. El equipo al que se conecta
#      el alumno desde él no se captura: sería la misma pantalla dos veces.
#    - Mosaico: abre la dirección http://127.0.0.1:… que sale arriba (Ctrl+clic). Con «Mensaje»
#      mandas un aviso a la pantalla de los alumnos marcados y ves quién lo ha leído.
#    - Todo se guarda en Escritorio/Capturas/<fecha>-<aula>/. Al terminar, se ve abriendo
#      index.html.
#    - Ctrl+C: para la captura en los Ubuntu instalados, trae lo que falte y termina.
#
#  Si este equipo se apaga de golpe, los alumnos siguen capturando 10 minutos. Al volver a
#  lanzarlo antes de 1 h continúa en la misma carpeta y recupera lo que falta.
#
#  Windows: todavía no. Log: ~/.local/state/IAC-IESMHP/supervision.log
#  Más detalle en CLAUDE.md. El programa es supervision.py; esto le pasa comun.sh.
# =============================================================================
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for a in "$@"; do
    case "$a" in
        -h|--help|--ayuda|-\?) sed -n '3,/^# ====/{/^# ====/d;s/^#  \{0,1\}//p}' "${BASH_SOURCE[0]}"; exit 0 ;;
    esac
done
[[ $EUID -ne 0 ]] || echo "[!] Mejor sin sudo: con tu usuario se usan tu clave SSH y tu Escritorio." >&2
for p in python3 ssh; do
    command -v "$p" >/dev/null || { echo "[ERR] Falta $p en este equipo." >&2; exit 1; }
done

set -a      # comun.sh, al entorno: de ahí lo lee supervision.py
# shellcheck disable=SC1091
source "$DIR/../../ISO/26.04/comun.sh"
set +a
exec python3 -IB "$DIR/supervision.py" "$@"
