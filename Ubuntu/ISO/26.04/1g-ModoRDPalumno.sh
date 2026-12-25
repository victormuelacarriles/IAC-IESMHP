#!/usr/bin/env bash
# =============================================================================
#  1g-ModoRDPalumno.sh  —  Modo RDP: da acceso al profesor que esté en la red
#
#  Lo lanza 1e-ModoRDPcapturas.sh cuando el usuario identificado es ALUMNO.
#  Busca en su red un equipo que publique una clave de profesor
#  (1f-ModoRDPprofesor.sh) y la autoriza para root, solo desde esa IP.
#
#    - Sin profesor: recorre la red cada BUSCA_PROFESOR_INTERVALO s.
#    - Con profesor: le pregunta solo a él (así sabe que este equipo sigue vivo)
#      y recorre la red entera cada minuto, por si aparece otro.
#    - Dos claves distintas: no acepta ninguna y lo avisa.
#    - El profesor deja de responder 2 min: se le retira el acceso.
#
#  El alumno ve en su terminal cuándo entra y sale el profesor. No toca las claves
#  de Autorizados.txt. Headless: no pregunta nada.
#  Log: /var/log/IAC-IESMHP/Ubuntu/1g-ModoRDPalumno.sh.log. Como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.1-20261225"   # 1.1: no coincide con 1c, que cambia el mismo fichero de claves

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

mkdir -p "$RAIZLOG"
exec >>"${RAIZLOG}/1g-ModoRDPalumno.sh.log" 2>&1 </dev/null
[[ $EUID -eq 0 ]] || { echo "Hay que ejecutarlo como root."; exit 1; }

avisa() {   # al log y al terminal del alumno
    echo "$(date '+%F %T') $*"
    [[ -c "${TERMINAL_RDP:-}" ]] || return 0
    { timeout 2 printf '\r%s [supervisión] %s\r\n' "$(date '+%T')" "$*" > "$TERMINAL_RDP"; } 2>/dev/null || true
}

AUTORIZADAS="/root/.ssh/authorized_keys"
MARCA="iac-profesor"        # comentario de las líneas que pone y quita este script
SIN_PROFESOR_MAX=120        # segundos sin respuesta para retirar el acceso
RECORRIDO=60                # segundos entre recorridos completos con profesor

# Deja como única clave de profesor la de «$1» (IPs separadas por comas) y «$2»;
# sin argumentos, ninguna. mv: sshd nunca lee el fichero a medias.
autoriza() (
    install -d -m 700 /root/.ssh
    exec 8< /root/.ssh && flock -w 5 8       # 1c-ModoRDPresto.sh cambia el mismo fichero
    nuevo="$(mktemp /root/.ssh/.autorizadas.XXXXXX)" || exit 1
    grep -sv " ${MARCA}\$" "$AUTORIZADAS" > "$nuevo"
    [[ $# -eq 0 ]] || printf 'from="%s" %s %s\n' "$1" "$2" "$MARCA" >> "$nuevo"
    chmod 600 "$nuevo" && mv -f "$nuevo" "$AUTORIZADAS"
)

echo "$(date '+%F %T') === 1g-ModoRDPalumno.sh (vs$VERSIONSCRIPT) iniciado (PID $$) ==="
trap 'autoriza; exit 0' TERM INT
autoriza
avisa "Buscando el equipo del profesor en la red..."

IPS=""; CLAVE=""; VISTO=0; RECORRIDA=-$RECORRIDO; DOBLE=0
while true; do
    # Con profesor, normalmente solo se le pregunta a él.
    if [[ -n "$IPS" ]] && (( SECONDS - RECORRIDA < RECORRIDO )); then
        mapfile -t HALLADAS < <(python3 -I "$_DIR/1g-BuscaClave.py" --alumno "$PUERTO_CLAVE_PROFESOR" ${IPS//,/ })
    else
        mapfile -t HALLADAS < <(python3 -I "$_DIR/1g-BuscaClave.py" --alumno "$PUERTO_CLAVE_PROFESOR")
        RECORRIDA=$SECONDS
    fi
    mapfile -t CLAVES < <(printf '%s\n' "${HALLADAS[@]}" | cut -d' ' -f2- | sed '/^$/d' | sort -u)

    if (( ${#CLAVES[@]} > 1 )); then
        if [[ $DOBLE -eq 0 ]]; then
            DOBLE=1
            avisa "AVISO: hay varias claves de profesor en la red ($(printf '%s\n' "${HALLADAS[@]}" | cut -d' ' -f1 | paste -sd' ')). No se acepta ninguna."
        fi
        autoriza; IPS=""; CLAVE=""
    elif (( ${#CLAVES[@]} == 1 )); then
        DOBLE=0; VISTO=$SECONDS
        ips="$(printf '%s\n' "${HALLADAS[@]}" | cut -d' ' -f1 | paste -sd,)"
        if [[ "$ips" != "$IPS" || "${CLAVES[0]}" != "$CLAVE" ]]; then
            if autoriza "$ips" "${CLAVES[0]}"; then
                IPS="$ips"; CLAVE="${CLAVES[0]}"
                avisa "El profesor (${IPS}) tiene acceso a este equipo."
            fi
        fi
    else
        DOBLE=0
        if [[ -n "$IPS" ]] && (( SECONDS - VISTO > SIN_PROFESOR_MAX )); then
            autoriza; IPS=""; CLAVE=""
            avisa "El equipo del profesor ya no responde: se le retira el acceso."
        fi
    fi
    # Un poco al azar, para que los alumnos no recorran la red a la vez.
    sleep $(( BUSCA_PROFESOR_INTERVALO + RANDOM % 4 )) &
    wait $!
done
