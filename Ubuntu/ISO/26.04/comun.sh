#!/bin/bash
# =============================================================================
#  comun.sh  —  Variables comunes de la cadena IAC-IESMHP (Ubuntu 26.04)
#
#  ÚNICO punto donde se definen las rutas y constantes "mágicas" del proyecto
#  (URL del repo en GitHub, /opt/IAC-IESMHP, /var/log/..., rutas de los
#  sub-scripts, ficheros de datos, redes/proxy de aula...).
#
#  Este fichero NO se ejecuta: se carga con `source` desde el resto de scripts.
#  Patrón de carga (scripts en ISO/26.04/):
#      _DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$_DIR/comun.sh"
#  Patrón de carga (scripts en ISO/26.04/utiles/):
#      _DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; source "$_DIR/comun.sh"
#
#  EXCEPCIÓN: 0b-Github.sh corre en el Live CD ANTES de clonar el repo, por lo
#  que todavía no puede hacer `source` de este fichero (no existe en disco).
#  Mantiene un pequeño bloque de arranque con GITHUB_USER/REPO que DEBE COINCIDIR
#  con lo definido aquí. Es la ÚNICA duplicación, inevitable por el orden de
#  arranque; tras clonar, 0b-Github.sh sí carga este comun.sh.
# =============================================================================

# Guarda de doble carga: si ya se cargó en este shell, no rehacer nada.
[ -n "${IAC_COMUN_CARGADO:-}" ] && return 0
IAC_COMUN_CARGADO=1

# ── Identidad del repositorio en GitHub ──────────────────────────────────────
GITHUB_USER="victormuelacarriles"
REPO="IAC-IESMHP"
RAMA="main"
GITREPO="https://github.com/${GITHUB_USER}/${REPO}.git"
# Base para descargar ficheros sueltos del repo sin clonarlo (raw):
GITRAW="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO}/refs/heads/${RAMA}"

# ── Distribución ─────────────────────────────────────────────────────────────
DISTRO="Ubuntu"
# Versión leída de /etc/os-release (p. ej. 26.04). Fallback a 26.04 si no se
# puede leer (re-ejecución manual fuera de un Ubuntu). El `|| true` evita que
# `set -e`/`pipefail` aborten al cargar este fichero.
versionDISTRO="$(grep VERSION_ID /etc/os-release 2>/dev/null | cut -d'"' -f2 || true)"
[ -n "$versionDISTRO" ] || versionDISTRO="26.04"

# ── Rutas en el sistema de ficheros ──────────────────────────────────────────
RAIZSCRIPTS="/opt/${REPO}"                              # clon del repo (lo crea 0b-Github.sh)
RAIZDISTRO="${RAIZSCRIPTS}/${DISTRO}/ISO/${versionDISTRO}"
RAIZUTILES="${RAIZDISTRO}/utiles"
RAIZANSIBLE="${RAIZSCRIPTS}/${DISTRO}/ansible"
RAIZLOG="/var/log/${REPO}/${DISTRO}"

# ── Scripts de la cadena (rutas absolutas en el equipo instalado) ────────────
SCRIPT_LIVECD="${RAIZDISTRO}/1-SetupLiveCD.sh"
SCRIPT_MODORDP="${RAIZDISTRO}/1b-ModoRDP.sh"    # modo RDP (cliente ligero), tecla «R»: parte rápida (Remmina)
SCRIPT_MODORDP_RESTO="${RAIZDISTRO}/1c-ModoRDPresto.sh"   # modo RDP: resto (SSH, desinstalar)
SCRIPT_MODORDP_USUARIO="${RAIZDISTRO}/1d-ModoRDPusuario.sh"   # modo RDP: usuario del dominio → Remmina a su equipo
SCRIPT_MODORDP_CAPTURAS="${RAIZDISTRO}/1e-ModoRDPcapturas.sh" # modo RDP: capturas de pantalla al NAS
SCRIPT_CHROOT="${RAIZDISTRO}/2-SetupSOdesdeLiveCD.sh"
SCRIPT_PRIMERINICIO="${RAIZDISTRO}/3-SetupPrimerInicio.sh"
SCRIPT_COMPROBACIONES="${RAIZDISTRO}/4-Comprobaciones.sh"
SCRIPT_NOMBREIP="${RAIZUTILES}/NombreIP.sh"
SCRIPT_AUTOANSIBLE="${RAIZUTILES}/Auto-Ansible.sh"

# ── Ficheros de datos ────────────────────────────────────────────────────────
FICHERO_MACS="${RAIZSCRIPTS}/macs.csv"          # copia en el clon del repo
URL_MACS="${GITRAW}/macs.csv"                   # descarga directa (NombreIP.sh)
FICHERO_AUTORIZADOS="${RAIZSCRIPTS}/Autorizados.txt"
# Matriz usuario del dominio → equipo (DATOS_USUARIOS de EnciendeAlumno.py).
# La usa 1d-ModoRDPusuario.sh; sin repo clonado, la descarga de GitHub.
FICHERO_USUARIOS_EQUIPOS="${RAIZSCRIPTS}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py"
URL_USUARIOS_EQUIPOS="${GITRAW}/${DISTRO}/utilesUbuntuControl/homeAlumno/EnciendeAlumno.py"

# ── Dominio (Directorio Activo) ──────────────────────────────────────────────
DOMINIO_AD="iesmhp.local"
DCS_AD="10.0.1.48 10.0.1.54"  # controladores de dominio, en orden de preferencia
DOMINIO_NETBIOS_AD="IESMHP"   # para CIFS se prueba primero este y luego DOMINIO_AD

# ── Modo RDP: capturas de pantalla en el NAS (1e-ModoRDPcapturas.sh) ─────────
# El NAS está en la .253 de la red del equipo (10.0.32.253, 10.0.72.253...) o,
# si ahí no responde por SMB (445), en NAS_IP_RESPALDO.
NAS_OCTETO="253"
NAS_IP_RESPALDO="10.0.1.100"
NAS_RUTA_CAPTURAS="PruebaRapidosX3/Actividad/Capturas"   # \\NAS\PruebaRapidosX3\Actividad\Capturas
CAPTURAS_INTERVALO=30         # segundos entre capturas que se suben al NAS
CAPTURAS_LOCAL_INTERVALO=5    # segundos entre capturas en el equipo del alumno (se conservan hasta apagar)
DIR_CAPTURAS_LOCAL="/var/lib/iac-capturas"               # en el Live está en memoria; solo root
# Supervisión desde el equipo del profesor (1f) y de los alumnos (1g). El puerto es
# menor que 1024 para que en modo RDP solo pueda abrirlo root.
PUERTO_CLAVE_PROFESOR=922
BUSCA_PROFESOR_INTERVALO=10   # segundos entre consultas de cada alumno
RECOGIDA_INTERVALO=10         # segundos entre recogidas de capturas del profesor
VIGILA_CLAVES_INTERVALO=30    # segundos entre comprobaciones de que solo hay una clave
# Supervisión desde un Ubuntu instalado (utilesUbuntuControl/Supervision). Usa también
# CAPTURAS_LOCAL_INTERVALO, CAPTURAS_INTERVALO (si solo puede capturar con destello),
# RECOGIDA_INTERVALO y, en el equipo del alumno, DIR_CAPTURAS_LOCAL.
SUPERVISION_BUSQUEDA=30       # segundos entre búsquedas de equipos en la red del aula
SUPERVISION_PUERTO_VISOR=9220 # el visor, solo en 127.0.0.1 del profesor (si está ocupado, otro)
SUPERVISION_SIN_PROFESOR=600  # segundos sin noticias del profesor para que el alumno deje de capturar
FICHERO_CRED_MODORDP="/run/iac-modordp/credenciales"     # 1d lo escribe, 1e lo lee y lo borra
FICHERO_SESION_MODORDP="/run/iac-modordp/sesion"         # 1d escribe usuario= y tipo= (P/A); lo leen 1c y 1e
# Mientras exista, la extensión iac-bloqueo@iesmhp.local cierra toda aplicación que
# no sea el terminal. Lo crea 1b y lo borra 1d. La extensión repite esta ruta.
FICHERO_BLOQUEO_MODORDP="/run/iac-modordp-bloqueo"
BLOQUEO_PANTALLA_PROFESOR=300 # segundos sin uso para bloquear la pantalla (solo profesores)
PREFIJO_CAPTURAS="ModoRdp"    # fijo: captura hecha desde un terminal tonto (modo RDP)

# ── Redes y proxy por aula ───────────────────────────────────────────────────
# Tercer octeto que identifica cada aula y proxy apt correspondiente. Se
# centralizan aquí aunque hoy sólo los usen NombreIP.sh y 3-SetupPrimerInicio.sh.
RED_IABD="10.0.72"            # aula IABD (CEIABD)
RED_SMRD="10.0.32"            # aula SMRD / SMRV
RED_ESO="10.0.33"             # AulaESO (clientes ligeros RDP): con DHCP aquí, 0b-Github.sh propone RDP por defecto
PROXY_IABD="http://10.0.72.140:3128"
PROXY_SMRD="http://10.0.32.119:3128"
