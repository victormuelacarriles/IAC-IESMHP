#!/usr/bin/env bash
# =============================================================================
#  1f-GuardaCapturas.sh  —  icono «Guardar capturas en el NAS» del profesor
#
#  Las capturas del equipo del profesor están en memoria: al apagar se pierden.
#  Este script copia la carpeta entera, con el visor, a:
#    //NAS/PruebaRapidosX3/Actividad/Capturas/<profesor>/<aaaammdd-hhmm>/
#  Se puede usar las veces que haga falta, también con el examen en marcha: cada
#  vez es una copia nueva y completa. Mientras se copia, la carpeta se llama
#  «<aaaammdd-hhmm>.incompleta»: si queda alguna así, esa copia no terminó.
#
#  Pide la contraseña del dominio cada vez: la del profesor no se guarda en ningún
#  sitio. Lo lanza el icono con sudo (el profesor lo tiene sin contraseña).
#  Log: /var/log/IAC-IESMHP/Ubuntu/1f-GuardaCapturas.sh.log
#  Uso: sudo bash 1f-GuardaCapturas.sh <carpeta de capturas>
# =============================================================================
set -uo pipefail

VERSIONSCRIPT="1.0-20261223"

_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$_DIR/comun.sh"

[[ $EUID -eq 0 ]] || { echo "Hay que ejecutarlo como root."; exit 1; }
ORIGEN="${1:?Falta la carpeta de capturas}"
mkdir -p "$RAIZLOG"
exec >>"${RAIZLOG}/1f-GuardaCapturas.sh.log" 2>&1
log() { echo "$(date '+%F %T') $*"; }

USUARIO_LIVE="${SUDO_USER:-ubuntu}"
[[ "$USUARIO_LIVE" == "root" ]] && USUARIO_LIVE="ubuntu"
RUNDIR="/run/user/$(id -u "$USUARIO_LIVE")"
WAYLAND_SOCK="$(cd "$RUNDIR" && ls -1 wayland-? 2>/dev/null | head -n1)"
ventana() {   # zenity en la sesión del profesor
    runuser -u "$USUARIO_LIVE" -- env XDG_RUNTIME_DIR="$RUNDIR" WAYLAND_DISPLAY="$WAYLAND_SOCK" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=${RUNDIR}/bus" \
        zenity --title="Guardar capturas en el NAS" --width=440 "$@" 2>/dev/null
}
fallo() { log "ERROR: $*"; ventana --error --no-markup --text="$*"; exit 1; }

exec 9>/run/iac-guarda-capturas.lock
flock -n 9 || { ventana --info --no-markup --text="Ya hay una copia en marcha."; exit 0; }

PROFESOR="$(sed -n 's/^usuario=//p' "$FICHERO_SESION_MODORDP" 2>/dev/null | head -n1)"
grep -qsx 'tipo=P' "$FICHERO_SESION_MODORDP" && [[ -n "$PROFESOR" ]] || fallo "Solo puede usarlo un profesor identificado."
[[ -n "$(find "$ORIGEN" -name "${PREFIJO_CAPTURAS}-*" -type f -print -quit 2>/dev/null)" ]] \
    || fallo "Todavía no hay capturas que guardar."
log "=== 1f-GuardaCapturas.sh (vs$VERSIONSCRIPT) — ${PROFESOR} ==="

# ── NAS: el de la red de este equipo o, si no responde, el de respaldo ───────
RED="$(hostname -I | tr ' ' '\n' | grep -m1 '^10\.' | cut -d. -f1-3)"
NAS=""
for ip in ${RED:+"${RED}.${NAS_OCTETO}"} "$NAS_IP_RESPALDO"; do
    timeout 3 bash -c "exec 3<>/dev/tcp/${ip}/445" 2>/dev/null && { NAS="$ip"; break; }
done
[[ -n "$NAS" ]] || fallo "No se encuentra el NAS. Las capturas siguen en este equipo: no lo apagues."

# ── Montaje con la contraseña del profesor ───────────────────────────────────
PUNTO="$(mktemp -d /run/iac-guarda.XXXXXX)"
CRED="$(mktemp /run/iac-guarda-cred.XXXXXX)"   # 600, en memoria
terminar() { rm -f "$CRED"; mountpoint -q "$PUNTO" && umount "$PUNTO"; rmdir "$PUNTO" 2>/dev/null; }
trap terminar EXIT
AVISO=""
until mountpoint -q "$PUNTO"; do
    PASS="$(ventana --entry --hide-text --text="${AVISO}Contraseña del dominio de ${PROFESOR}:")" \
        || { log "Cancelado."; exit 0; }
    [[ -n "$PASS" ]] || continue
    printf 'username=%s\npassword=%s\ndomain=%s\n' "$PROFESOR" "$PASS" "$DOMINIO_NETBIOS_AD" > "$CRED"
    unset PASS
    # Un solo intento por contraseña: varios fallos bloquean la cuenta.
    if ! SALIDA="$(timeout 40 mount -t cifs "//${NAS}/${NAS_RUTA_CAPTURAS%%/*}" "$PUNTO" \
            -o "credentials=${CRED},uid=0,gid=0,file_mode=0600,dir_mode=0700,vers=3.0,nobrl" 2>&1)"; then
        log "mount: ${SALIDA}"
        grep -q 'error(13)' <<<"$SALIDA" \
            || fallo "No se pudo abrir la carpeta del NAS. Las capturas siguen en este equipo: no lo apagues."
        AVISO="El NAS no ha aceptado la contraseña. "
    fi
done
rm -f "$CRED"

# ── Copia ────────────────────────────────────────────────────────────────────
FECHA="$(date '+%Y%m%d-%H%M')"
BASE="${NAS_RUTA_CAPTURAS#*/}/${PROFESOR}"
[[ ! -e "${PUNTO}/${BASE}/${FECHA}" ]] || FECHA="$(date '+%Y%m%d-%H%M%S')"   # otra en el mismo minuto
PARCIAL="${PUNTO}/${BASE}/${FECHA}.incompleta"
mkdir -p "$PARCIAL" || fallo "No se pudo crear la carpeta en el NAS (¿permisos?)."
log "Copiando ${ORIGEN} a //${NAS}/${NAS_RUTA_CAPTURAS}/${PROFESOR}/${FECHA}"

# Sin los ficheros a medio recoger (empiezan por punto). 24 = alguno desapareció
# mientras se copiaba (se borran los antiguos si falta memoria): no es un error.
rsync -rt --no-inc-recursive --exclude='.*' --info=progress2 "${ORIGEN%/}/" "$PARCIAL/" \
    > >(stdbuf -oL tr '\r' '\n' | stdbuf -oL grep -oE '[0-9]+%' | stdbuf -oL tr -d '%' \
        | ventana --progress --no-cancel --auto-close --text="Copiando las capturas al NAS...") 
RC=$?
[[ $RC -eq 0 || $RC -eq 24 ]] \
    || fallo "La copia al NAS ha fallado (rsync: ${RC}). Las capturas siguen en este equipo: no lo apagues."
sync -f "$PARCIAL" 2>/dev/null
mv "$PARCIAL" "${PUNTO}/${BASE}/${FECHA}" || fallo "La copia terminó, pero no se pudo renombrar ${FECHA}.incompleta."

CUANTAS="$(find "${PUNTO}/${BASE}/${FECHA}" -name "${PREFIJO_CAPTURAS}-*" -type f -not -path '*/mini/*' | wc -l)"
log "Guardadas ${CUANTAS} capturas."
cd /; umount "$PUNTO"   # que no quede el NAS abierto mientras se lee el aviso
ventana --info --no-markup --text="Guardadas ${CUANTAS} capturas en el NAS (${NAS}):

${NAS_RUTA_CAPTURAS}/${PROFESOR}/${FECHA}

Abre index.html de esa carpeta para verlas."
exit 0
