#!/usr/bin/env bash
# =============================================================================
#  1f-ModoRDPprofesor.sh  —  Modo RDP: el equipo del profesor supervisa el aula
#
#  Lo lanza 1e-ModoRDPcapturas.sh cuando el usuario identificado es PROFESOR.
#  No depende del NAS. Pensado para exámenes, en un aula con red propia:
#
#    1. Crea un par de claves SSH para esta sesión. La privada no sale de aquí.
#    2. Publica la pública en una carpeta web de solo lectura y sin contraseña:
#       http://<IP>:PUERTO_CLAVE_PROFESOR/ (1f-PublicaClave.py). Los alumnos la
#       buscan en su red y la autorizan para root (1g-ModoRDPalumno.sh).
#    3. Recorre la red cada VIGILA_CLAVES_INTERVALO s y avisa si otro equipo
#       publica una clave (suplantación, u otro profesor con sesión abierta).
#    4. Cada RECOGIDA_INTERVALO s trae las capturas de todos los alumnos a
#       «Escritorio/Capturas» (1f-RecogeCapturas.py). «ssh SMRV30» ya funciona.
#    5. Capturas/index.html (1f-Visor.html): mosaico del aula con línea de tiempo.
#    6. Icono «Guardar capturas en el NAS» en el escritorio (1f-GuardaCapturas.sh).
#       Aquí todo está en memoria: lo que no se guarde se pierde al apagar.
#
#  Al terminar (se identifica un alumno en este equipo) retira la clave y guarda
#  las capturas en /root, donde el alumno no puede verlas.
#
#  Headless: no pregunta nada. Avisos en el terminal del modo RDP (TERMINAL_RDP).
#  Log: /var/log/IAC-IESMHP/Ubuntu/1f-ModoRDPprofesor.sh.log. Como root.
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.1-20261223"   # 1.1: visor (Capturas/index.html) e icono para guardar en el NAS

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

mkdir -p "$RAIZLOG"
exec >>"${RAIZLOG}/1f-ModoRDPprofesor.sh.log" 2>&1 </dev/null
[[ $EUID -eq 0 ]] || { echo "Hay que ejecutarlo como root."; exit 1; }

avisa() {   # al log y al terminal del profesor
    echo "$(date '+%F %T') $*"
    [[ -c "${TERMINAL_RDP:-}" ]] || return 0
    { timeout 2 printf '\r%s [supervisión] %s\r\n' "$(date '+%T')" "$*" > "$TERMINAL_RDP"; } 2>/dev/null || true
}

USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"
UID_LIVE="$(id -u "$USUARIO_LIVE")"; GID_LIVE="$(id -g "$USUARIO_LIVE")"
HOME_LIVE="$(getent passwd "$USUARIO_LIVE" | cut -d: -f6)"
como_usuario() {
    runuser -u "$USUARIO_LIVE" -- env HOME="$HOME_LIVE" XDG_RUNTIME_DIR="/run/user/${UID_LIVE}" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${UID_LIVE}/bus" "$@"
}

CLAVE="${HOME_LIVE}/.ssh/iac-profesor"
SSH_ALUMNOS="${HOME_LIVE}/.ssh/iac-alumnos.conf"
ESCRITORIO="$(como_usuario xdg-user-dir DESKTOP)"
ESCRITORIO="${ESCRITORIO:-${HOME_LIVE}/Desktop}"
CAPTURAS="${ESCRITORIO}/Capturas"
ICONO="${ESCRITORIO}/iac-guardar-capturas.desktop"
DIR_ALUMNOS="/run/iac-profesor/alumnos"

echo "$(date '+%F %T') === 1f-ModoRDPprofesor.sh (vs$VERSIONSCRIPT) iniciado (PID $$) ==="

terminar() {
    trap - EXIT TERM INT
    rm -f "$CLAVE" "$CLAVE.pub" "$SSH_ALUMNOS" "$ICONO"
    if [[ -d "$CAPTURAS" ]]; then
        mv "$CAPTURAS" "/root/Capturas-$(date '+%Y%m%d-%H%M%S')"
    fi
    echo "$(date '+%F %T') Fin: clave retirada y capturas en /root."
    kill 0
}
trap terminar EXIT TERM INT

# ── 1. Clave de esta sesión ──────────────────────────────────────────────────
install -d -m 700 -o "$UID_LIVE" -g "$GID_LIVE" "${HOME_LIVE}/.ssh"
rm -f "$CLAVE" "$CLAVE.pub"
como_usuario ssh-keygen -q -t ed25519 -N '' -C '' -f "$CLAVE" \
    || { avisa "AVISO: no se pudo crear la clave SSH: no hay supervisión."; exit 1; }
CONF="${HOME_LIVE}/.ssh/config"
grep -qs 'iac-alumnos.conf' "$CONF" \
    || como_usuario sh -c 'printf "Include iac-alumnos.conf\n" >> "$1"; chmod 600 "$1"' _ "$CONF"

# ── 2. Publicarla ────────────────────────────────────────────────────────────
rm -rf /run/iac-profesor
install -d -m 755 /run/iac-profesor
install -d -m 755 -o "$UID_LIVE" -g "$GID_LIVE" "$DIR_ALUMNOS"
awk '{print $1, $2}' "$CLAVE.pub" > /run/iac-profesor/clave.pub
while true; do
    python3 -I "$_DIR/1f-PublicaClave.py" "$PUERTO_CLAVE_PROFESOR" /run/iac-profesor/clave.pub \
        "$DIR_ALUMNOS" "$UID_LIVE" "$GID_LIVE"
    echo "$(date '+%F %T') La publicación de la clave se ha parado: se relanza."
    sleep 5
done &

# ── Visor e icono de guardar ─────────────────────────────────────────────────
install -d -o "$UID_LIVE" -g "$GID_LIVE" "$CAPTURAS" "$CAPTURAS/visor"
install -m 644 -o "$UID_LIVE" -g "$GID_LIVE" "$_DIR/1f-Visor.html" "$CAPTURAS/index.html"
cat > "$ICONO" <<EOF
[Desktop Entry]
Type=Application
Name=Guardar capturas en el NAS
Icon=document-save
Exec=sudo -n bash "$_DIR/1f-GuardaCapturas.sh" "$CAPTURAS"
Terminal=false
EOF
chown "$UID_LIVE:$GID_LIVE" "$ICONO"; chmod 755 "$ICONO"
# Sin esta marca el escritorio lo trata como un fichero de texto.
como_usuario gio set "$ICONO" metadata::trusted true || echo "No se pudo marcar el icono como de confianza."

# ── 3. Recoger las capturas ──────────────────────────────────────────────────
while true; do
    como_usuario python3 -I "$_DIR/1f-RecogeCapturas.py" "$DIR_ALUMNOS" "$CLAVE" "$CAPTURAS" \
        "$SSH_ALUMNOS" "$RECOGIDA_INTERVALO" "$DIR_CAPTURAS_LOCAL" "$FICHERO_USUARIOS_EQUIPOS" \
        | while IFS= read -r linea; do avisa "$linea"; done
    echo "$(date '+%F %T') La recogida se ha parado: se relanza."
    sleep 5
done &

avisa "Supervisión activa. Para ver el aula, abre index.html en la carpeta Capturas del escritorio."
avisa "Antes de apagar, usa el icono «Guardar capturas en el NAS»: aquí se pierden."
avisa "Para entrar en el equipo de un alumno: ssh <usuario>  (p. ej. ssh SMRV30)"

# ── 4. Vigilar que nadie más publica una clave ───────────────────────────────
declare -A AVISADA=()
MIA="$(cat /run/iac-profesor/clave.pub)"
while true; do
    declare -A AHORA=()
    while read -r ip clave; do
        [[ -n "$ip" && "$clave" != "$MIA" ]] || continue
        AHORA[$ip]=1
        [[ -z "${AVISADA[$ip]:-}" ]] || continue
        AVISADA[$ip]=1
        avisa "¡ATENCIÓN! El equipo ${ip} también publica una clave de profesor. Los alumnos no aceptarán ninguna hasta que se apague."
        como_usuario notify-send -u critical "Otra clave de profesor en la red" \
            "La publica el equipo ${ip}. Los alumnos no aceptan ninguna mientras haya dos." 2>/dev/null || true
    done < <(python3 -I "$_DIR/1g-BuscaClave.py" "$PUERTO_CLAVE_PROFESOR")
    for ip in "${!AVISADA[@]}"; do
        [[ -n "${AHORA[$ip]:-}" ]] || { unset "AVISADA[$ip]"; avisa "El equipo ${ip} ya no publica ninguna clave."; }
    done
    unset AHORA
    sleep "$VIGILA_CLAVES_INTERVALO" &
    wait $!
done
