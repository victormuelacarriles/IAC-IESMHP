#!/bin/bash
# =============================================================================
# comun-monitor.sh — ÚNICA fuente de verdad de rutas y constantes del sistema de
# monitorización de conexiones (recogida de accesos RDP/SSH/local de SMRD e IABD).
#
# Lo cargan (source) todos los scripts de Monitor/Scripts y Monitor/ConfiguraMonitor.
# Exporta las variables MON_* para que los scripts Python (procesa.py, informe.py...)
# las lean del entorno: los .py NO tienen rutas propias.
#
# Para cambiar algo SOLO en la VM de control, sin tocar git, usa el fichero de
# ajustes locales $MON_CONF (/etc/IAC-IESMHP/monitor.conf): se carga al final y
# puede sobrescribir cualquier variable de aquí.
# =============================================================================

MON_VERSION="1.0 (2026-12-14)"

# --- Rutas del repositorio (se calculan desde la ubicación de este fichero) ---
# Este fichero vive en <repo>/Ubuntu/utilesUbuntuControl/root/Monitor/Scripts/
MON_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MON_RAIZ="$(cd "$MON_SCRIPTS/.." && pwd)"                 # .../Monitor
MON_REPO="$(cd "$MON_SCRIPTS/../../../../.." && pwd)"      # raíz del repo IAC-IESMHP

# --- Ficheros de datos del repo ---
MON_MACS="$MON_REPO/macs.csv"
# EnciendeAlumno.py: la copia que se ejecuta es la del home de "alumno" y puede ser
# más nueva que la de git (ver homeAlumno/CLAUDE.md). Si existe, manda esa.
if [[ -r /home/alumno/EnciendeAlumno.py ]]; then
    MON_ENCIENDE_ALUMNO="/home/alumno/EnciendeAlumno.py"
else
    MON_ENCIENDE_ALUMNO="$MON_REPO/Ubuntu/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py"
fi

# --- Datos recogidos, configuración local y logs de la VM de control ---
MON_DATOS="/srv/conexiones"                  # datos personales: 2750 root:$MON_GRUPO
MON_CONF="${MON_CONF:-/etc/IAC-IESMHP/monitor.conf}"   # ajustes locales (opcional; se puede
                                             # cambiar desde el entorno, p. ej. para pruebas)
MON_LOGS="/var/log/IAC-IESMHP/Monitor"       # logs de cada ejecución
MON_GRUPO="iac-monitor"                      # grupo con permiso de lectura de los datos
MON_LOCK="/run/lock/iac-monitor.lock"        # evita dos recogidas a la vez

# --- Aulas: prefijo del equipo en macs.csv -> red /24 (3er octeto = aula) ---
MON_AULAS="SMRD IABD"
MON_RED_SMRD="10.0.32"
MON_RED_IABD="10.0.72"

# --- Acceso SSH a los equipos (root con clave, solo comandos de lectura) ---
MON_IP_CONTROL="10.0.32.252"                 # esta VM: sus sesiones son "sistema"
MON_CUENTAS_LOCALES="usuario admdistancia"  # cuentas locales de la imagen (UID 1000/1001)
MON_RAFAGA_SESIONES=5                        # >= N sesiones SSH seguidas (< 60 s entre ellas), mismo
                                             # origen y equipo = automatización (Ansible): "sistema"
MON_ORIGENES_ADMIN="10.0.32.138"             # IPs desde las que se administra (Ansible de SMRD-18):
                                             # una cuenta de ALUMNO que entra por SSH desde aquí = "sistema"
MON_CLAVE_SSH=""                             # vacío = la primera que exista de las de abajo
for _k in /root/.ssh/id_ed25519 /root/.ssh/id_ecdsa /root/.ssh/id_rsa; do
    [[ -z "$MON_CLAVE_SSH" && -r "$_k" ]] && MON_CLAVE_SSH="$_k"
done
unset _k
MON_KNOWN_HOSTS="$MON_DATOS/estado/known_hosts"   # known_hosts propio (accept-new)
MON_SSH_TIMEOUT_CONEXION=8                   # s para abrir la conexión SSH
MON_TIMEOUT_EQUIPO=240                       # s máximos de recogida por equipo
MON_PARALELO=10                              # equipos a la vez

# --- Qué se recoge del journal (SYSLOG_IDENTIFIER, -t). NO grep por texto. ---
# OJO: PAM de GDM registra con identificador "gdm-password]" (CON el corchete). Sin
# esas dos variantes no llega ninguna sesión RDP ni local gráfica (fallo del 14/12/2026).
MON_IDENTIFICADORES="gdm-password] gdm-password gdm-autologin] gdm-autologin gdm-launch-environment] gdm-launch-environment gdm3 gnome-remote-desktop-daemon sshd sshd-session login systemd-logind systemd-shutdown"
MON_SOLAPE_MIN=60                            # min de solape con la recogida anterior (se deduplica)

# --- Pasada de recuperación (05:10): WoL a los que llevan tiempo sin leerse ---
MON_HORAS_RECUPERACION=20                    # sin lectura OK en estas horas -> se despierta
MON_ESPERA_WOL=240                           # s esperando a que responda el SSH tras el WoL
MON_WOL_FALLOS_MAX=3                         # tras N fallos seguidos de WoL...
MON_WOL_DIA_SEMANAL=7                        # ...solo se reintenta este día (1=lunes ... 7=domingo)

# --- Apagado programado de cada aula (para estimar el fin de sesiones wtmp sin cierre) ---
# Horas del cron de ApagaEquiposSinConexion.sh. Vacío = el aula no tiene apagado
# programado conocido (IABD [VERIFICAR]) y esas sesiones quedan con duración desconocida.
MON_APAGADO_SMRD="21 23 1 3 5 7"
MON_APAGADO_IABD=""
MON_SIN_APAGADO="SMRD-18"                    # equipos que NO siguen el apagado programado

# --- Retención (protección de datos, §9) ---
MON_DIAS_CONSERVACION=455                    # curso académico + 3 meses, aprox.
MON_ZONA="Europe/Madrid"                     # zona horaria de los informes

# --- Python (python3 del sistema; necesita python3-openpyxl para el Excel) ---
MON_PYTHON="/usr/bin/python3"
export PYTHONDONTWRITEBYTECODE=1                # sin __pycache__ dentro del repo clonado

# --- Ajustes locales de la VM (sobrescriben lo anterior) ---
# shellcheck disable=SC1090
[[ -r "$MON_CONF" ]] && source "$MON_CONF"

export MON_VERSION MON_SCRIPTS MON_RAIZ MON_REPO MON_MACS MON_ENCIENDE_ALUMNO \
       MON_DATOS MON_CONF MON_LOGS MON_GRUPO MON_LOCK MON_AULAS MON_RED_SMRD MON_RED_IABD \
       MON_IP_CONTROL MON_CUENTAS_LOCALES MON_RAFAGA_SESIONES MON_ORIGENES_ADMIN MON_CLAVE_SSH MON_KNOWN_HOSTS MON_SSH_TIMEOUT_CONEXION \
       MON_TIMEOUT_EQUIPO MON_PARALELO MON_IDENTIFICADORES MON_SOLAPE_MIN \
       MON_HORAS_RECUPERACION MON_ESPERA_WOL MON_WOL_FALLOS_MAX MON_WOL_DIA_SEMANAL \
       MON_APAGADO_SMRD MON_APAGADO_IABD MON_SIN_APAGADO MON_DIAS_CONSERVACION \
       MON_ZONA MON_PYTHON

# Red de un aula: mon_red SMRD -> 10.0.32
mon_red() { local v="MON_RED_$1"; echo "${!v}"; }

# Log con fecha a stdout (el que llama decide a qué fichero va)
mon_log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
