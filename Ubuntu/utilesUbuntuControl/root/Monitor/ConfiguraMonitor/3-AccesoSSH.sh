#!/bin/bash
# 3-AccesoSSH.sh — Acceso SSH de la VM a los equipos (como root, con clave). NO conecta.
#  - Si root no tiene clave, crea una ed25519 (la recogida fallará con "Permission denied"
#    hasta que su clave pública esté en Autorizados.txt y llegue a los equipos).
#  - Comprueba si la clave pública está en Autorizados.txt del repo.
#  - Crea el known_hosts propio del monitor ($MON_KNOWN_HOSTS). La recogida usa
#    StrictHostKeyChecking=accept-new: acepta equipos nuevos pero FALLA (y avisa) si la
#    clave de un equipo cambia (p. ej. tras reinstalarlo):
#        ssh-keygen -f $MON_KNOWN_HOSTS -R <ip>
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"

if [[ -z "$MON_CLAVE_SSH" ]]; then
    echo "[WARN] root no tiene clave SSH: se crea /root/.ssh/id_ed25519"
    install -d -m 0700 /root/.ssh
    ssh-keygen -q -t ed25519 -N "" -C "iac-monitor@$(hostname)" -f /root/.ssh/id_ed25519 </dev/null
    MON_CLAVE_SSH=/root/.ssh/id_ed25519
fi
echo "Clave SSH: $MON_CLAVE_SSH"
PUB="$MON_CLAVE_SSH.pub"
[[ -r "$PUB" ]] || ssh-keygen -y -f "$MON_CLAVE_SSH" > "$PUB"
CLAVE=$(awk '{print $2}' "$PUB")
AUT="$MON_REPO/Autorizados.txt"
if [[ -r "$AUT" ]] && grep -qF "$CLAVE" "$AUT"; then
    echo "[OK] Su clave pública está en Autorizados.txt (la imagen la instala en /root/.ssh/authorized_keys)."
else
    echo "[WARN] Su clave pública NO está en $AUT. Añádela al repo y despliégala en los equipos:"
    cat "$PUB"
    echo "       (Si la VM ya apaga equipos por SSH con OTRA clave, pon esa en MON_CLAVE_SSH de $MON_CONF.)"
fi

install -d -m 2750 -o root -g "$MON_GRUPO" "$(dirname "$MON_KNOWN_HOSTS")"
[[ -e "$MON_KNOWN_HOSTS" ]] || install -m 0640 -o root -g "$MON_GRUPO" /dev/null "$MON_KNOWN_HOSTS"
echo "known_hosts del monitor: $MON_KNOWN_HOSTS ($(grep -c . "$MON_KNOWN_HOSTS" 2>/dev/null || echo 0) equipos conocidos)"
