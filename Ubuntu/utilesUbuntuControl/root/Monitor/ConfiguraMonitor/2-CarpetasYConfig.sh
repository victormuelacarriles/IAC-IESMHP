#!/bin/bash
# 2-CarpetasYConfig.sh [usuario]
# Crea el grupo de lectura ($MON_GRUPO), la carpeta de datos ($MON_DATOS) con permisos
# 2750 root:$MON_GRUPO (datos personales: ni públicos ni compartidos), los logs y, si no
# existe, $MON_CONF a partir de monitor.conf.plantilla. Con [usuario], lo mete en el grupo.
set -u
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=../Scripts/comun-monitor.sh
source "$DIR/../Scripts/comun-monitor.sh"
USUARIO="${1:-}"

getent group "$MON_GRUPO" >/dev/null || { groupadd --system "$MON_GRUPO" && echo "Grupo $MON_GRUPO creado."; }
if [[ -n "$USUARIO" ]]; then
    if id "$USUARIO" >/dev/null 2>&1; then
        # gpasswd y no usermod: usermod solo admite usuarios de /etc/passwd y falla con los
        # del dominio (SSSD); gpasswd vale para los dos.
        gpasswd -a "$USUARIO" "$MON_GRUPO" >/dev/null && echo "$USUARIO añadido al grupo $MON_GRUPO (vale en su próxima sesión)."
    else
        echo "[ERR] El usuario $USUARIO no existe"; exit 1
    fi
fi

mkdir -p "$MON_DATOS"/{bruto,procesado,informes,estado/equipos,tmp} "$MON_LOGS"
chown -R root:"$MON_GRUPO" "$MON_DATOS"
chmod 2750 "$MON_DATOS"
find "$MON_DATOS" -type d -exec chmod 2750 {} +
find "$MON_DATOS" -type f -exec chmod 0640 {} +
chmod 0750 "$MON_DATOS/tmp"
echo "Datos: $MON_DATOS ($(stat -c '%A %U:%G' "$MON_DATOS"))"

# Logs del monitor: legibles por el grupo (setgid: los .log nuevos heredan el grupo)
chown root:"$MON_GRUPO" "$MON_LOGS"
chmod 2750 "$MON_LOGS"
find "$MON_LOGS" -maxdepth 1 -type f -name '*.log*' -exec chown root:"$MON_GRUPO" {} + -exec chmod 0640 {} +
echo "Logs:  $MON_LOGS ($(stat -c '%A %U:%G' "$MON_LOGS"))"

mkdir -p "$(dirname "$MON_CONF")"
if [[ -e "$MON_CONF" ]]; then
    echo "Ajustes locales: $MON_CONF ya existe (no se toca)."
else
    install -m 0644 "$DIR/monitor.conf.plantilla" "$MON_CONF"
    echo "Ajustes locales: creado $MON_CONF (todo comentado: valen los valores de comun-monitor.sh)."
fi
