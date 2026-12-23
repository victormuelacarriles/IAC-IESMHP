#!/usr/bin/env bash
# =============================================================================
#  0a-CreaISO.sh
#  Genera una ISO de Ubuntu Desktop personalizada con instalación automática UEFI.
#  La ISO arranca también en placas BIOS/Legacy (v1.7), pero ahí 0b-Github.sh
#  solo ofrece el modo RDP: la instalación exige UEFI.
#
#  Uso:
#    sudo ./0a-CreaISO.sh <iso_origen> <0b-Github.sh> [iso_salida] [fondo.png]
#
#  ARQUITECTURA:
#    El autoinstall de Ubuntu solo actúa como disparador de arranque:
#    early-commands lanza 0b-Github.sh, que clona el repo y ejecuta
#    1-SetupLiveCD.sh (instalación completa manual desde el entorno live).
#    Subiquity nunca particiona ni instala nada por su cuenta.

# =============================================================================

set -euo pipefail

VERSIONSCRIPT="1.11-20261223"      #Versión del script (1.11: arrancando por red, el Live se queda con una sola IP; embebe 1f y 1g (supervisión del profesor); 1.10: la actualización de paquetes ignora el origen file:/cdrom, que la hacía fallar siempre; 1.9: embebe 1e-ConvierteWebp.py y la extensión GNOME iac-bloqueo; 1.8: embebe la extensión GNOME iac-captura (captura sin destello); 1.7: ISO híbrida BIOS+UEFI (en BIOS solo modo RDP, lo decide 0b); 1.1: actualiza paquetes del squashfs; 1.2: embebe 1b-ModoRDP.sh; 1.3: embebe 1c y el wrapper ya no hace apt antes de 0b; 1.4: embebe 1d; 1.5: embebe 1e; 1.6: embebe 1d-BindAD.py/1e-CapturaPortal.py + macs.csv, y pre-instala git en la ISO)

# ─────────────────────────────────────────────────────────────────────────────
# PARÁMETROS Y VARIABLES
# ─────────────────────────────────────────────────────────────────────────────
SOURCE_ISO="${1:?ERROR: Debes indicar la ISO de origen.
  Uso: $0 <iso_origen> <0b-Github.sh> [iso_salida] [fondo.png]}"
PERSO_SCRIPT="${2:?ERROR: Debes indicar el script de personalización (0b-Github.sh).}"
OUTPUT_ISO="${3:-ubuntu-custom-desktop-uefi.iso}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WALLPAPER_PNG="${4:-${SCRIPT_DIR}/imagenesIES/FondoIES-Ubuntu.png}"
# Modo RDP (cliente ligero): se embebe en la ISO en /iac-iesmhp/ con su comun.sh
# y las claves SSH, para poder usarlo aunque no se pueda clonar el repo.
RDP_SCRIPT="${SCRIPT_DIR}/1b-ModoRDP.sh"
RDP_RESTO_SCRIPT="${SCRIPT_DIR}/1c-ModoRDPresto.sh"
RDP_USUARIO_SCRIPT="${SCRIPT_DIR}/1d-ModoRDPusuario.sh"
RDP_CAPTURAS_SCRIPT="${SCRIPT_DIR}/1e-ModoRDPcapturas.sh"
RDP_BIND_PY="${SCRIPT_DIR}/1d-BindAD.py"            # bind LDAP de 1d (código aparte)
RDP_CAPTURAS_PY="${SCRIPT_DIR}/1e-CapturaPortal.py" # captura por el portal de 1e (código aparte)
RDP_EXT_BLOQUEO="${SCRIPT_DIR}/iac-bloqueo@iesmhp.local" # extensión GNOME Shell: sin aplicaciones hasta identificarse (1b)
RDP_WEBP_PY="${SCRIPT_DIR}/1e-ConvierteWebp.py"     # PNG → WebP de 1e (código aparte)
RDP_SUPERVISION=(1f-ModoRDPprofesor.sh 1f-PublicaClave.py 1f-RecogeCapturas.py
                 1f-Visor.html 1f-GuardaCapturas.sh 1g-ModoRDPalumno.sh 1g-BuscaClave.py)   # supervisión del profesor (los lanza 1e)
RDP_EXT_CAPTURA="${SCRIPT_DIR}/iac-captura@iesmhp.local" # extensión GNOME Shell: captura sin destello (1e)
COMUN_SH="${SCRIPT_DIR}/comun.sh"
AUTORIZADOS_TXT="$(cd "${SCRIPT_DIR}/../../.." && pwd)/Autorizados.txt"
MACS_CSV="$(cd "${SCRIPT_DIR}/../../.." && pwd)/macs.csv"   # fallback para el modo por defecto de 0b

WORK_DIR="$(mktemp -d /tmp/iso_build_XXXXXX)"
ISO_DIR="${WORK_DIR}/iso"
SQUASHFS_DIR="${WORK_DIR}/squashfs"

# ─────────────────────────────────────────────────────────────────────────────
# COLORES Y LIMPIEZA
# ─────────────────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
log()   { echo -e "${GREEN}[+]${NC} $*"; }
info()  { echo -e "${CYAN}[i]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
err()   { echo -e "${RED}[✗]${NC} $*" >&2; exit 1; }
step()  { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }

cleanup() {
    # Primero desmontar el chroot de actualización (si un error lo dejó montado):
    # un rm -rf con /dev, /proc o /sys montados dentro borraría el sistema host.
    desmontar_chroot
    if findmnt -rn -o TARGET | grep -q "^${WORK_DIR}"; then
        warn "Quedan montajes bajo ${WORK_DIR}; no se borra (revísalo con: findmnt | grep ${WORK_DIR})"
        return
    fi
    log "Limpiando directorio temporal: ${WORK_DIR}"
    rm -rf --one-file-system "${WORK_DIR}"
}
trap cleanup EXIT

# ─────────────────────────────────────────────────────────────────────────────
# 0. VERIFICACIONES
# ─────────────────────────────────────────────────────────────────────────────
check_root() {
    step "Verificando permisos de ejecucion"
    if [[ "$EUID" -ne 0 ]]; then
        err "Este script debe ejecutarse como root.\n  Uso: sudo $0 ${SOURCE_ISO} ${PERSO_SCRIPT} ${OUTPUT_ISO}"
    fi
    log "Ejecutando como root: OK"
}

check_deps() {
    step "Verificando dependencias"
    local missing=()
    for dep in xorriso mtools file openssl sfdisk unsquashfs mksquashfs chroot findmnt; do
        if command -v "$dep" &>/dev/null; then
            log "  $dep → OK"
        else
            missing+=("$dep")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        err "Faltan dependencias: ${missing[*]}\n  Instálalas con: sudo apt install squashfs-tools ${missing[*]}"
    fi
}

check_inputs() {
    step "Verificando ficheros de entrada"
    [[ -f "$SOURCE_ISO" ]]    || err "No se encuentra la ISO: ${SOURCE_ISO}"
    [[ -f "$PERSO_SCRIPT" ]]  || err "No se encuentra el script: ${PERSO_SCRIPT}"
    if [[ "$(realpath "$SOURCE_ISO")" == "$(realpath "$OUTPUT_ISO")" ]]; then
        err "La ISO de origen y la de salida son el mismo fichero."
    fi
    log "0a-CreaISO   : vs${VERSIONSCRIPT}"
    log "ISO origen   : ${SOURCE_ISO}"
    log "0b-Github.sh : ${PERSO_SCRIPT}"
    log "ISO salida   : ${OUTPUT_ISO}"
    log "Wallpaper    : ${WALLPAPER_PNG}"
    [[ -f "$WALLPAPER_PNG" ]] || err "No se encuentra el PNG: ${WALLPAPER_PNG}"
    log "Modo RDP     : ${RDP_SCRIPT}"
    [[ -f "$RDP_SCRIPT" ]] || err "No se encuentra el script del modo RDP: ${RDP_SCRIPT}"
    [[ -f "$RDP_RESTO_SCRIPT" ]] || err "No se encuentra el script del modo RDP: ${RDP_RESTO_SCRIPT}"
    [[ -f "$RDP_USUARIO_SCRIPT" ]] || err "No se encuentra el script del modo RDP: ${RDP_USUARIO_SCRIPT}"
    [[ -f "$RDP_CAPTURAS_SCRIPT" ]] || err "No se encuentra el script del modo RDP: ${RDP_CAPTURAS_SCRIPT}"
    [[ -f "$COMUN_SH" ]]   || err "No se encuentra comun.sh: ${COMUN_SH}"
    [[ -f "$AUTORIZADOS_TXT" ]] || warn "No se encuentra ${AUTORIZADOS_TXT} (claves SSH del modo RDP)."
}

# ─────────────────────────────────────────────────────────────────────────────
# 1. EXTRAER ISO
# ─────────────────────────────────────────────────────────────────────────────
extract_iso() {
    step "Extrayendo ISO → ${ISO_DIR}"
    mkdir -p "${ISO_DIR}"
    xorriso -osirrox on -indev "$SOURCE_ISO" -extract / "${ISO_DIR}" 2>/dev/null || err "xorriso falló al extraer."
    chmod -R u+w "${ISO_DIR}"
    log "Extracción completada"
}

# ─────────────────────────────────────────────────────────────────────────────
# 1b. ACTUALIZAR PAQUETES DEL SQUASHFS (opcional, por defecto activado)
# ─────────────────────────────────────────────────────────────────────────────
# Objetivo: que el full-upgrade de 3-SetupPrimerInicio.sh tenga poco o nada que
# descargar en cada equipo. Se actualiza UNA vez aquí, en el equipo de desarrollo.
#
# Cómo: el sistema instalado es la unión (overlayfs) de las capas
#   minimal.squashfs + minimal.standard.squashfs + minimal.standard.live.squashfs
# (igual que hace 1-SetupLiveCD.sh antes del rsync). Se montan las capas
# inferiores en solo lectura y la capa desempaquetada (${SQUASHFS_DIR}) como
# UPPERDIR: todo lo que cambia apt queda escrito en esa capa, con el formato de
# overlayfs (whiteouts/opaque) que ya usan las capas de Ubuntu. Después el flujo
# normal la vuelve a empaquetar con mksquashfs.
#
# El KERNEL se retiene (apt-mark hold): el Live CD arranca con casper/vmlinuz
# de la ISO y 2-SetupSOdesdeLiveCD.sh evita a propósito instalar kernels en el
# chroot (cuelgues de postinst). El kernel nuevo lo trae 3-SetupPrimerInicio.sh.
#
# Desactivar : sudo ACTUALIZAR_PAQUETES=0 ./0a-CreaISO.sh ...
# Con proxy  : sudo APT_PROXY=http://10.0.72.140:3128 ./0a-CreaISO.sh ...
ACTUALIZAR_PAQUETES="${ACTUALIZAR_PAQUETES:-1}"
APT_PROXY="${APT_PROXY:-}"
CHROOT_DIR=""            # punto de montaje del chroot (lo usa cleanup)
CHROOT_MOUNTS=()         # montajes a deshacer, en orden de creación

desmontar_chroot() {
    local i
    for (( i=${#CHROOT_MOUNTS[@]}-1; i>=0; i-- )); do
        umount -l "${CHROOT_MOUNTS[$i]}" 2>/dev/null || true
    done
    CHROOT_MOUNTS=()
}

montar() {   # montar <destino> <args de mount...>
    local dest="$1"; shift
    mount "$@" "$dest" || err "No se pudo montar ${dest}"
    CHROOT_MOUNTS+=("$dest")
}

actualizar_paquetes_squashfs() {
    local squashfs_path="$1"

    if [[ "$ACTUALIZAR_PAQUETES" != "1" ]]; then
        info "ACTUALIZAR_PAQUETES=${ACTUALIZAR_PAQUETES} → se omite la actualización de paquetes"
        return 0
    fi
    step "Actualizando paquetes del sistema (chroot sobre las capas squashfs)"
    local t0=$SECONDS

    # ── Capas inferiores: prefijos del nombre de la capa elegida ──────────
    #   minimal.standard.live.squashfs → minimal.standard.squashfs, minimal.squashfs
    # Con un único filesystem.squashfs no hay capas inferiores.
    local casper_dir base lower="" n=0
    casper_dir="$(dirname "$squashfs_path")"
    base="$(basename "$squashfs_path" .squashfs)"
    while [[ "$base" == *.* ]]; do
        base="${base%.*}"
        local f="${casper_dir}/${base}.squashfs"
        if [[ -f "$f" ]]; then
            local mnt="${WORK_DIR}/lower${n}"
            mkdir -p "$mnt"
            montar "$mnt" -o loop,ro "$f"
            lower="${lower:+${lower}:}${mnt}"     # más específica primero (izquierda)
            log "  Capa inferior: $(basename "$f")"
            (( n++ )) || true
        fi
    done

    if [[ -n "$lower" ]]; then
        CHROOT_DIR="${WORK_DIR}/merged"
        mkdir -p "$CHROOT_DIR" "${WORK_DIR}/ovl_work"
        # redirect_dir/index/metacopy off: la capa resultante debe ser una capa
        # overlay "simple", válida para casper y para el overlay de 1-SetupLiveCD.sh.
        montar "$CHROOT_DIR" -t overlay overlay \
            -o "lowerdir=${lower},upperdir=${SQUASHFS_DIR},workdir=${WORK_DIR}/ovl_work,redirect_dir=off,index=off,metacopy=off"
    else
        CHROOT_DIR="${SQUASHFS_DIR}"
    fi

    # ── Sistemas de ficheros virtuales + DNS ───────────────────────────────
    montar "${CHROOT_DIR}/proc"    -t proc  proc
    montar "${CHROOT_DIR}/sys"     -t sysfs sysfs
    montar "${CHROOT_DIR}/dev"     --bind /dev
    montar "${CHROOT_DIR}/dev/pts" --bind /dev/pts
    montar "${CHROOT_DIR}/run"     -t tmpfs tmpfs     # nada de /run acaba en la capa
    # /etc/resolv.conf suele ser enlace a /run/systemd/resolve/stub-resolv.conf:
    # se crea su destino en el tmpfs con el DNS del host.
    local resolv_link
    resolv_link="$(readlink "${CHROOT_DIR}/etc/resolv.conf" 2>/dev/null || true)"
    if [[ "$resolv_link" == */run/* ]]; then
        local resolv_dst="${CHROOT_DIR}/run/${resolv_link#*/run/}"
        mkdir -p "$(dirname "$resolv_dst")"
        cp -L /etc/resolv.conf "$resolv_dst"
    else
        [[ -f "${CHROOT_DIR}/etc/resolv.conf" ]] || touch "${CHROOT_DIR}/etc/resolv.conf"
        montar "${CHROOT_DIR}/etc/resolv.conf" --bind "$(readlink -f /etc/resolv.conf)"
    fi

    # El Live trae como origen de paquetes el propio CD (cdrom.sources, URI
    # file:/cdrom). Aquí no está montado y apt-get update falla ENTERO: la ISO
    # salía sin actualizar y sin git. Se tapa con un fichero vacío (bind mount),
    # así que en la imagen queda tal cual.
    local fuente
    : > "${WORK_DIR}/fuente_vacia"
    for fuente in "${CHROOT_DIR}"/etc/apt/sources.list.d/*; do
        [[ -f "$fuente" ]] && grep -qE '(cdrom:|file:/+cdrom)' "$fuente" || continue
        montar "$fuente" --bind "${WORK_DIR}/fuente_vacia"
        log "  Origen de paquetes ignorado al crear la ISO: $(basename "$fuente")"
    done

    # Que ningún postinst arranque servicios dentro del chroot
    printf '#!/bin/sh\nexit 101\n' > "${CHROOT_DIR}/usr/sbin/policy-rc.d"
    chmod +x "${CHROOT_DIR}/usr/sbin/policy-rc.d"

    local apt_opts=(-y -o Dpkg::Options::="--force-confold" -o Dpkg::Options::="--force-confdef")
    [[ -n "$APT_PROXY" ]] && apt_opts+=(-o Acquire::http::Proxy="$APT_PROXY") \
                          && info "  Proxy apt: ${APT_PROXY}"
    local en_chroot=(chroot "$CHROOT_DIR" /usr/bin/env -i
        PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LANG=C.UTF-8
        DEBIAN_FRONTEND=noninteractive)

    local ok=1
    if ! "${en_chroot[@]}" apt-get "${apt_opts[@]}" update </dev/null; then
        warn "apt-get update falló (¿sin red/proxy?) → la ISO se genera SIN actualizar"
        ok=0
    fi

    if [[ "$ok" -eq 1 ]]; then
        # Retener kernel/módulos/cabeceras (ver cabecera de la sección)
        local kernel_pkgs
        mapfile -t kernel_pkgs < <("${en_chroot[@]}" dpkg-query -W -f='${Package}\n' \
            | grep -E '^linux-(generic|image|headers|modules|signed|main-modules|hwe|tools|virtual)' || true)
        if [[ ${#kernel_pkgs[@]} -gt 0 ]]; then
            "${en_chroot[@]}" apt-mark hold "${kernel_pkgs[@]}" >/dev/null
            log "  Kernel retenido (${#kernel_pkgs[@]} paquetes linux-*)"
        fi

        info "  Paquetes a actualizar: $("${en_chroot[@]}" apt-get -s "${apt_opts[@]}" full-upgrade </dev/null | grep -c '^Inst ' || true)"
        "${en_chroot[@]}" apt-get "${apt_opts[@]}" full-upgrade </dev/null \
            || { desmontar_chroot; err "apt-get full-upgrade falló en el chroot (capa a medio actualizar: no se genera la ISO)."; }
        "${en_chroot[@]}" apt-get "${apt_opts[@]}" autoremove --purge </dev/null || true

        # git en la ISO: 0b-Github.sh clona el repo con él. Pre-instalado aquí,
        # el clonado no depende de un `apt-get install git` en caliente (más
        # rápido y robusto, y funciona aunque apt no tenga red en el aula). No
        # fatal si falla (0b lo instalaría por red).
        "${en_chroot[@]}" apt-get "${apt_opts[@]}" install git </dev/null \
            && log "  git incluido en la ISO (clonado del repo)" \
            || warn "  No se pudo incluir git (0b lo instalará por red si hace falta)"

        # cifs-utils para 1e-ModoRDPcapturas.sh (montar el NAS en modo RDP): así
        # no depende de instalarlo por red en el aula. No fatal si falla.
        "${en_chroot[@]}" apt-get "${apt_opts[@]}" install cifs-utils </dev/null \
            && log "  cifs-utils incluido en la ISO (capturas modo RDP)" \
            || warn "  No se pudo incluir cifs-utils (1e lo instalará por red si hace falta)"

        [[ ${#kernel_pkgs[@]} -gt 0 ]] && "${en_chroot[@]}" apt-mark unhold "${kernel_pkgs[@]}" >/dev/null
    fi

    # ── Limpieza: que la capa no crezca con cachés ni restos del chroot ────
    "${en_chroot[@]}" apt-get clean </dev/null || true
    rm -f  "${CHROOT_DIR}/usr/sbin/policy-rc.d"
    rm -rf "${CHROOT_DIR}"/var/lib/apt/lists/* "${CHROOT_DIR}"/tmp/* "${CHROOT_DIR}"/root/.bash_history
    desmontar_chroot
    CHROOT_DIR=""

    [[ "$ok" -eq 1 ]] && log "Paquetes actualizados en $(( (SECONDS - t0) / 60 )) min $(( (SECONDS - t0) % 60 )) s"
    return 0
}

# ─────────────────────────────────────────────────────────────────────────────
# 2. PERSONALIZAR ENTORNO LIVE (SQUASHFS)
# ─────────────────────────────────────────────────────────────────────────────
customize_squashfs() {
    step "Personalizando el entorno Live (SquashFS)"

    # ── Localizar el/los ficheros .squashfs ───────────────────────────────
    # Ubuntu cambia el nombre según versión:
    #   <= 23.04  -> casper/filesystem.squashfs
    #   24.04+    -> casper/ubuntu-desktop.squashfs  (u otro nombre)
    log "Buscando ficheros .squashfs en la ISO..."
    local all_squashfs=()
    mapfile -t all_squashfs < <(find "${ISO_DIR}" -type f -name "*.squashfs" | sort)

    if [[ ${#all_squashfs[@]} -eq 0 ]]; then
        warn "No se encontro ningun .squashfs. Estructura real de la ISO extraida:"
        find "${ISO_DIR}" -maxdepth 3 | sort | sed "s|${ISO_DIR}||" | head -60 | sed 's/^/    /'
        warn "Ficheros grandes (>100 MB):"
        find "${ISO_DIR}" -size +100M -printf "    %s  %p\n" 2>/dev/null | sort -rn | head -10
        err "No se encontro ningun .squashfs. Revisa la estructura listada arriba."
    fi

    local squashfs_path
    if [[ ${#all_squashfs[@]} -eq 1 ]]; then
        squashfs_path="${all_squashfs[0]}"
        log "SquashFS encontrado: ${squashfs_path#"${ISO_DIR}/"}"
    else
        info "Se encontraron ${#all_squashfs[@]} ficheros .squashfs:"
        for f in "${all_squashfs[@]}"; do
            info "  $(du -sh "$f" | cut -f1)  ->  ${f#"${ISO_DIR}/"}"
        done

        # Ubuntu 24.04+ usa capas superpuestas (overlayfs):
        #   minimal.squashfs              → sistema base (~3 GB)
        #   minimal.standard.squashfs    → paquetes estándar
        #   minimal.standard.live.squashfs → escritorio GNOME + sesión live  ← aquí está gnome-terminal y autostart
        #   minimal.*.squashfs           → paquetes de idioma
        #
        # Para añadir un autostart de escritorio debemos modificar la capa LIVE,
        # no la base. Buscamos primero *.live.squashfs (sin enhanced-secureboot).
        local live_layer
        live_layer=$(printf "%s\n" "${all_squashfs[@]}" \
            | grep -v "enhanced-secureboot" \
            | grep "\.live\.squashfs$" \
            | head -1)

        if [[ -n "$live_layer" ]]; then
            squashfs_path="$live_layer"
            log "Capa live seleccionada: ${squashfs_path#"${ISO_DIR}/"}"
        else
            # Fallback: la mayor (Ubuntu < 24.04 con filesystem.squashfs unico)
            squashfs_path=$(du -s "${all_squashfs[@]}" | sort -rn | head -1 | awk '{print $2}')
            warn "No se encontro capa live especifica, usando la mayor: ${squashfs_path#"${ISO_DIR}/"}"
        fi
    fi

    log "Desempaquetando SquashFS..."
    unsquashfs -d "${SQUASHFS_DIR}" "${squashfs_path}" || err "Fallo al desempaquetar SquashFS."

    actualizar_paquetes_squashfs "${squashfs_path}"

    log "Copiando 0b-Github.sh al sistema Live"
    cp "${PERSO_SCRIPT}" "${SQUASHFS_DIR}/0b-Github.sh"
    chmod +x "${SQUASHFS_DIR}/0b-Github.sh"

    # ── Modo RDP embebido (/iac-iesmhp/) ───────────────────────────────────
    # 0b-Github.sh (tecla «R») lanza YA esta copia de 1b-ModoRDP.sh (Remmina,
    # sin esperar a la red) y, tras clonar, el 1c-ModoRDPresto.sh del repo; si no
    # hay GitHub o el clonado falla, usa esta copia de 1c. Ambos cargan comun.sh
    # de su misma carpeta; 1b toma de ahí Autorizados.txt (claves SSH de root).
    log "Copiando 1b/1c/1d/1e-ModoRDP*.sh (+ .py + extensión captura) + comun.sh + Autorizados.txt + macs.csv a /iac-iesmhp/ del Live"
    install -d -m 755 "${SQUASHFS_DIR}/iac-iesmhp"
    install -m 755 "${RDP_SCRIPT}" "${SQUASHFS_DIR}/iac-iesmhp/1b-ModoRDP.sh"
    install -m 755 "${RDP_RESTO_SCRIPT}" "${SQUASHFS_DIR}/iac-iesmhp/1c-ModoRDPresto.sh"
    install -m 755 "${RDP_USUARIO_SCRIPT}" "${SQUASHFS_DIR}/iac-iesmhp/1d-ModoRDPusuario.sh"
    install -m 755 "${RDP_CAPTURAS_SCRIPT}" "${SQUASHFS_DIR}/iac-iesmhp/1e-ModoRDPcapturas.sh"
    install -m 644 "${RDP_BIND_PY}" "${SQUASHFS_DIR}/iac-iesmhp/1d-BindAD.py"
    install -m 644 "${RDP_CAPTURAS_PY}" "${SQUASHFS_DIR}/iac-iesmhp/1e-CapturaPortal.py"
    install -m 644 "${RDP_WEBP_PY}" "${SQUASHFS_DIR}/iac-iesmhp/1e-ConvierteWebp.py"
    for f in "${RDP_SUPERVISION[@]}"; do
        install -m 755 "${SCRIPT_DIR}/${f}" "${SQUASHFS_DIR}/iac-iesmhp/${f}"
    done
    # Extensión de captura sin destello: en el sistema del Live (para que esté ya
    # en disco y 1e solo tenga que habilitarla) y en /iac-iesmhp/ (respaldo).
    if [[ -d "${RDP_EXT_CAPTURA}" ]]; then
        EXT_DST_SYS="${SQUASHFS_DIR}/usr/share/gnome-shell/extensions/iac-captura@iesmhp.local"
        install -d -m 755 "${EXT_DST_SYS}"
        install -m 644 "${RDP_EXT_CAPTURA}/metadata.json" "${EXT_DST_SYS}/metadata.json"
        install -m 644 "${RDP_EXT_CAPTURA}/extension.js"   "${EXT_DST_SYS}/extension.js"
        install -d -m 755 "${SQUASHFS_DIR}/iac-iesmhp/iac-captura@iesmhp.local"
        install -m 644 "${RDP_EXT_CAPTURA}/metadata.json" "${SQUASHFS_DIR}/iac-iesmhp/iac-captura@iesmhp.local/metadata.json"
        install -m 644 "${RDP_EXT_CAPTURA}/extension.js"   "${SQUASHFS_DIR}/iac-iesmhp/iac-captura@iesmhp.local/extension.js"
        log "  Extensión de captura sin destello embebida (sistema + /iac-iesmhp/)."
    else
        warn "  Sin ${RDP_EXT_CAPTURA}: el modo RDP capturará por el portal (con destello)."
    fi
    # Extensión que bloquea las aplicaciones hasta identificarse: solo en el
    # sistema del Live, porque GNOME Shell no carga las que se añaden después.
    [[ -f "${RDP_EXT_BLOQUEO}/extension.js" ]] || err "No se encuentra la extensión del modo RDP: ${RDP_EXT_BLOQUEO}"
    EXT_DST_SYS="${SQUASHFS_DIR}/usr/share/gnome-shell/extensions/iac-bloqueo@iesmhp.local"
    install -d -m 755 "${EXT_DST_SYS}"
    install -m 644 "${RDP_EXT_BLOQUEO}/metadata.json" "${RDP_EXT_BLOQUEO}/extension.js" "${EXT_DST_SYS}/"
    log "  Extensión de bloqueo de aplicaciones embebida."
    install -m 644 "${COMUN_SH}"   "${SQUASHFS_DIR}/iac-iesmhp/comun.sh"
    if [[ -f "${AUTORIZADOS_TXT}" ]]; then
        install -m 644 "${AUTORIZADOS_TXT}" "${SQUASHFS_DIR}/iac-iesmhp/Autorizados.txt"
    else
        warn "  Sin ${AUTORIZADOS_TXT}: el modo RDP sin GitHub no tendrá claves SSH para root."
    fi
    if [[ -f "${MACS_CSV}" ]]; then
        install -m 644 "${MACS_CSV}" "${SQUASHFS_DIR}/iac-iesmhp/macs.csv"
    else
        warn "  Sin ${MACS_CSV}: 0b decidirá el modo por defecto solo con la descarga de GitHub."
    fi

    # ── Arranque por red: una sola IP ──────────────────────────────────────
    # El initramfs pide IP para montar el NFS y después NetworkManager pide otra.
    # Se identifican distinto ante el DHCP (el initramfs con un DUID, «duid ll»;
    # NetworkManager con la MAC), así que el equipo acababa con DOS direcciones.
    # Antes de que arranque NetworkManager se le da el identificador del
    # initramfs: el DHCP le devuelve la misma IP y el NFS no se entera.
    install -d -m 755 "${SQUASHFS_DIR}/usr/local/sbin"   # la capa live no lo trae
    cat > "${SQUASHFS_DIR}/usr/local/sbin/iac-ip-unica.sh" << 'IPEOF'
#!/bin/sh
# Lo crea 0a-CreaISO.sh. /run/net-<interfaz>.conf lo deja el initramfs.
mkdir -p /run/NetworkManager/conf.d
for f in /run/net-*.conf; do
    [ -f "$f" ] || continue
    dev="${f#/run/net-}"; dev="${dev%.conf}"
    mac="$(cat "/sys/class/net/$dev/address" 2>/dev/null)" || continue
    # ff + IAID (4 últimos bytes de la MAC) + DUID-LL (0003 0001 MAC)
    printf '[connection-iac-%s]\nmatch-device=mac:%s\nipv4.dhcp-client-id=ff:%s:00:03:00:01:%s\n' \
        "$dev" "$mac" "${mac#*:*:}" "$mac"
done > /run/NetworkManager/conf.d/90-iac-ip-unica.conf
IPEOF
    chmod 755 "${SQUASHFS_DIR}/usr/local/sbin/iac-ip-unica.sh"
    cat > "${SQUASHFS_DIR}/etc/systemd/system/iac-ip-unica.service" << 'IPEOF'
[Unit]
Description=IAC-IESMHP: una sola IP al arrancar por red
ConditionPathExistsGlob=/run/net-*.conf
Before=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/iac-ip-unica.sh

[Install]
WantedBy=NetworkManager.service
IPEOF
    install -d -m 755 "${SQUASHFS_DIR}/etc/systemd/system/NetworkManager.service.wants"
    ln -sf ../iac-ip-unica.service "${SQUASHFS_DIR}/etc/systemd/system/NetworkManager.service.wants/iac-ip-unica.service"
    log "Arranque por red: servicio iac-ip-unica instalado (una sola IP)."

    # ── Desactivar el instalador predeterminado de Ubuntu ──────────────────
    # Ubuntu 22.04 y anteriores: ubiquity / installer lanzados desde /etc/xdg/autostart/
    # Ubuntu 24.04+: ubuntu-desktop-bootstrap es un snap; su .desktop está en
    #   /snap/ubuntu-desktop-bootstrap/<rev>/meta/gui/ y se activa via xdg-autostart.
    #   Se neutraliza creando un override en /etc/xdg/autostart/ con Hidden=true.
    step "Desactivando instalador predeterminado de Ubuntu"

    # Instaladores legacy (ubiquity / subiquity / calamares)
    local installer_desktops=(
        "${SQUASHFS_DIR}/etc/xdg/autostart/ubiquity.desktop"
        "${SQUASHFS_DIR}/etc/xdg/autostart/installer.desktop"
        "${SQUASHFS_DIR}/etc/xdg/autostart/install-ubuntu.desktop"
        "${SQUASHFS_DIR}/etc/xdg/autostart/io.calamares.calamares.desktop"
    )
    for f in "${installer_desktops[@]}"; do
        if [[ -f "$f" ]]; then
            if grep -q "X-GNOME-Autostart-enabled" "$f"; then
                sed -i 's/^X-GNOME-Autostart-enabled=.*/X-GNOME-Autostart-enabled=false/' "$f"
            else
                echo "X-GNOME-Autostart-enabled=false" >> "$f"
            fi
            log "  Instalador legacy desactivado: $(basename "$f")"
        fi
    done

    # ubuntu-desktop-bootstrap (snap, Ubuntu 24.04+)
    # Su .desktop real está dentro del snap (solo lectura); lo anulamos con un
    # override en /etc/xdg/autostart/ que GNOME session lee con prioridad.
    mkdir -p "${SQUASHFS_DIR}/etc/xdg/autostart"
    cat > "${SQUASHFS_DIR}/etc/xdg/autostart/ubuntu-desktop-bootstrap.desktop" << 'BSEOF'
[Desktop Entry]
Type=Application
Name=Ubuntu Desktop Bootstrap
X-GNOME-Autostart-enabled=false
Hidden=true
BSEOF
    log "  ubuntu-desktop-bootstrap desactivado vía override en /etc/xdg/autostart/"

    # ── Deshabilitar snapd completamente ──────────────────────────────────
    # En Ubuntu 26.04 live, snapd tarda 2-3 minutos en el seeding (14+ snaps).
    # Para nuestro caso de uso (solo ejecutar el script de instalación), no
    # necesitamos ningún snap. Al deshabilitar snapd:
    #   - El arranque pasa de ~3 min a ~10 s
    #   - ubuntu-desktop-bootstrap (instalador) queda bloqueado definitivamente
    #     porque es un snap gestionado por snapd
    step "Desactivando snapd para acelerar el arranque"

    mkdir -p "${SQUASHFS_DIR}/etc/systemd/system"
    ln -sf /dev/null "${SQUASHFS_DIR}/etc/systemd/system/snapd.service"
    ln -sf /dev/null "${SQUASHFS_DIR}/etc/systemd/system/snapd.socket"
    ln -sf /dev/null "${SQUASHFS_DIR}/etc/systemd/system/snapd.seeded.service"
    log "  snapd.service, snapd.socket y snapd.seeded.service enmascarados"

    # ── Script wrapper: se copia al sistema live y lo llama el .desktop ────
    # Usar un script separado evita los problemas de comillas anidadas en
    # el campo Exec= del .desktop.
    log "Creando script wrapper /usr/local/bin/iac-iesmhp-run.sh en el squashfs"
    mkdir -p "${SQUASHFS_DIR}/usr/local/bin"
    cat > "${SQUASHFS_DIR}/usr/local/bin/iac-iesmhp-run.sh" << 'WRAPEOF'
#!/usr/bin/env bash
# Lanzado por el autostart de GNOME al arrancar el Live CD.
# Ejecuta 0b-Github.sh mostrando toda la salida en el terminal.
set -uo pipefail

LOG_FILE="/tmp/iac-install.log"

echo ""
echo "╔══════════════════════════════════════════╗"
echo "║   IAC-IESMHP  —  Script de instalación   ║"
echo "╚══════════════════════════════════════════╝"
echo ""
echo "  Log: ${LOG_FILE}"
echo "  Script: /0b-Github.sh"
echo "  Inicio: $(date)"
echo ""
echo "──────────────────────────────────────────"

# Cerrar el instalador estándar si todavía está activo
sudo systemctl stop snap.ubuntu-desktop-bootstrap.subiquity-server.service 2>/dev/null || true
pkill -f "ubuntu-desktop-bootstrap" 2>/dev/null || true

# Nada de apt aquí: 0b-Github.sh pregunta el modo LO PRIMERO. El apt-get
# update, git, openssh-server y la contraseña ubuntu/ubuntu que se hacían aquí
# retrasaban la pregunta; ahora los hace 0b después de elegir (SSH y
# contraseña solo en Instalación).
echo "Lanzamos el script de arranque (0b-Github.sh)..."
# </dev/null: sin terminal como stdin, ningún apt-get de la cadena (0b → 1 → 2)
# puede quedar DETENIDO (estado 'T') al tener stdout = tee (bug 2026-09-25).
sudo /bin/bash /0b-Github.sh </dev/null 2>&1 | tee "${LOG_FILE}"
EXIT_CODE=${PIPESTATUS[0]}

echo ""
echo "──────────────────────────────────────────"
if [[ "${EXIT_CODE}" -eq 0 ]]; then
    echo "✓  Script finalizado correctamente ($(date))."
else
    echo "✗  El script terminó con error — código de salida: ${EXIT_CODE}"
    echo "   Log completo en: ${LOG_FILE}"
fi
echo ""
echo "  Este terminal permanece abierto. Escribe 'exit' para cerrarlo."
exec bash
WRAPEOF
    chmod +x "${SQUASHFS_DIR}/usr/local/bin/iac-iesmhp-run.sh"
    log "Script wrapper creado."

    # ── Script de lanzamiento de terminal (auto-detección) ─────────────────
    # Necesario porque kgx (GNOME Console) puede no estar en todas las ISOs.
    log "Creando script de lanzamiento de terminal /usr/local/bin/iac-iesmhp-launch.sh"
    cat > "${SQUASHFS_DIR}/usr/local/bin/iac-iesmhp-launch.sh" << 'LAUNCHEOF'
#!/usr/bin/env bash
SCRIPT=/usr/local/bin/iac-iesmhp-run.sh
# Fondo de escritorio en el Live CD (se ejecuta con el entorno gráfico del usuario ubuntu)
FONDO=file:///usr/share/backgrounds/iac-iesmhp.png
gsettings set org.gnome.desktop.background picture-uri      "$FONDO" 2>/dev/null || true
gsettings set org.gnome.desktop.background picture-uri-dark "$FONDO" 2>/dev/null || true
gsettings set org.gnome.desktop.background picture-options  'zoom'   2>/dev/null || true
if command -v gnome-terminal >/dev/null 2>&1; then
    exec gnome-terminal -- "$SCRIPT"
elif command -v kgx >/dev/null 2>&1; then
    exec kgx -- "$SCRIPT"
elif command -v xterm >/dev/null 2>&1; then
    exec xterm -e "$SCRIPT"
elif command -v x-terminal-emulator >/dev/null 2>&1; then
    exec x-terminal-emulator -e "$SCRIPT"
fi
LAUNCHEOF
    chmod +x "${SQUASHFS_DIR}/usr/local/bin/iac-iesmhp-launch.sh"
    log "Script de lanzamiento creado."

    # ── Autostart .desktop ─────────────────────────────────────────────────
    # Ubuntu live: el home del usuario 'ubuntu' puede preexistir en el squashfs
    # o crearse desde /etc/skel al primer login. Se escribe en ambos sitios
    # para cubrir los dos casos.
    #
    # NOTA: Ubuntu 23.10+ reemplaza gnome-terminal por GNOME Console (kgx).
    # Se usa 'kgx' como terminal. Si la ISO es anterior a 23.10 y no tiene kgx,
    # sustituye 'kgx' por 'gnome-terminal --maximize' en el campo Exec= siguiente.
    log "Creando entrada de autostart en squashfs"
    local autostart_locations=(
        "${SQUASHFS_DIR}/etc/skel/.config/autostart"
        "${SQUASHFS_DIR}/home/ubuntu/.config/autostart"
    )
    for autostart_dir in "${autostart_locations[@]}"; do
        mkdir -p "${autostart_dir}"
        cat > "${autostart_dir}/iac-iesmhp-setup.desktop" << 'DESKTOPEOF'
[Desktop Entry]
Type=Application
Name=Instalacion IAC-IESMHP
Comment=Lanza el script de configuracion con salida visible en terminal
Exec=/usr/local/bin/iac-iesmhp-launch.sh
Terminal=false
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=5
DESKTOPEOF
        log "  .desktop escrito en: ${autostart_dir}"
    done

    # ── Fondo de escritorio ────────────────────────────────────────────────
    step "Instalando fondo de escritorio en el squashfs"
    mkdir -p "${SQUASHFS_DIR}/usr/share/backgrounds"
    cp "${WALLPAPER_PNG}" "${SQUASHFS_DIR}/usr/share/backgrounds/iac-iesmhp.png"
    log "  PNG copiado → /usr/share/backgrounds/iac-iesmhp.png"

    # Perfil dconf: asegura que el sistema db tenga efecto en el sistema instalado
    mkdir -p "${SQUASHFS_DIR}/etc/dconf/profile"
    if [[ ! -f "${SQUASHFS_DIR}/etc/dconf/profile/user" ]]; then
        printf 'user-db:user\nsystem-db:local\n' > "${SQUASHFS_DIR}/etc/dconf/profile/user"
        log "  Perfil dconf creado: user-db:user / system-db:local"
    fi

    # Override dconf para el fondo (plantilla que 2-SetupSO compila en el chroot)
    mkdir -p "${SQUASHFS_DIR}/etc/dconf/db/local.d"
    cat > "${SQUASHFS_DIR}/etc/dconf/db/local.d/01-wallpaper" << 'DCONFEOF'
[org/gnome/desktop/background]
picture-uri='file:///usr/share/backgrounds/iac-iesmhp.png'
picture-uri-dark='file:///usr/share/backgrounds/iac-iesmhp.png'
picture-options='zoom'
DCONFEOF
    log "  Override dconf creado: /etc/dconf/db/local.d/01-wallpaper"

    # Plymouth: logos personalizados en la capa live del squashfs.
    # El Live CD monta todas las capas squashfs en un overlayfs; la capa live es la superior,
    # así que sus ficheros tienen prioridad sobre los de capas inferiores.
    # Plymouth (fase spinner, después de que casper monta el squashfs) lee de este overlayfs,
    # por lo que nuestras imágenes reemplazan las de Ubuntu durante la instalación.
    local _bgrt_src="${SCRIPT_DIR}/imagenesIES/bgrt-fallback.png"
    local _wm_src="${SCRIPT_DIR}/imagenesIES/watermark.png"
    if [[ -f "$_bgrt_src" ]] && [[ -f "$_wm_src" ]]; then
        for _plym_dir in \
            "${SQUASHFS_DIR}/usr/share/plymouth/themes/spinner" \
            "${SQUASHFS_DIR}/usr/share/plymouth/themes/bgrt"; do
            mkdir -p "$_plym_dir"
            cp "$_bgrt_src" "${_plym_dir}/bgrt-fallback.png"
            log "  bgrt-fallback.png → ${_plym_dir#"${SQUASHFS_DIR}"}"
        done
        mkdir -p "${SQUASHFS_DIR}/usr/share/plymouth/themes/spinner"
        cp "$_wm_src" "${SQUASHFS_DIR}/usr/share/plymouth/themes/spinner/watermark.png"
        log "  watermark.png → /usr/share/plymouth/themes/spinner/"
    else
        warn "Plymouth: faltan imágenes en imagenesIES/ — Live CD usará logos Ubuntu"
    fi

    # GDM: NO se toca custom.conf en el squashfs.
    # Casper escribe /etc/gdm3/custom.conf en tiempo de ejecución para habilitar
    # el auto-login de 'ubuntu' en el Live CD. Si ponemos AutomaticLoginEnable=false
    # aquí, ese valor prevalece y el Live CD se queda en la pantalla de login.
    # El sistema instalado lo gestiona 2-SetupSOdesdeLiveCD.sh (chroot) +
    # 3-SetupPrimerInicio.sh (post-upgrade), que son las capas correctas.

    # ── Zona horaria del Live CD ───────────────────────────────────────────────
    step "Configurando zona horaria Europe/Madrid en el squashfs"
    ln -sf /usr/share/zoneinfo/Europe/Madrid "${SQUASHFS_DIR}/etc/localtime"
    echo "Europe/Madrid" > "${SQUASHFS_DIR}/etc/timezone"
    log "  Zona horaria Live CD: Europe/Madrid"

    log "Reempaquetando SquashFS..."
    rm "${squashfs_path}"
    mksquashfs "${SQUASHFS_DIR}" "${squashfs_path}" -noappend || err "Fallo al reempaquetar SquashFS."

    log "Entorno Live personalizado."
}

# ─────────────────────────────────────────────────────────────────────────────
# 3. PERSONALIZAR PLYMOUTH EN EL INITRD DEL LIVE CD
# ─────────────────────────────────────────────────────────────────────────────
customize_plymouth_initrd() {
    step "Personalizando Plymouth en el initrd del Live CD"

    local initrd_path="${ISO_DIR}/casper/initrd"
    local bgrt_png="${SCRIPT_DIR}/imagenesIES/bgrt-fallback.png"
    local watermark_png="${SCRIPT_DIR}/imagenesIES/watermark.png"

    if [[ ! -f "$initrd_path" ]]; then
        warn "No se encontró casper/initrd — splash del Live CD sin personalizar."
        return 0
    fi
    if [[ ! -f "$bgrt_png" ]] || [[ ! -f "$watermark_png" ]]; then
        warn "Faltan imágenes Plymouth en imagenesIES/ — splash del Live CD sin personalizar."
        return 0
    fi

    local overlay_dir="${WORK_DIR}/plymouth_initrd_overlay"
    local found_bgrt=0
    local found_watermark=0

    # Detectar rutas reales con lsinitramfs si está disponible (initramfs-tools)
    if command -v lsinitramfs &>/dev/null; then
        log "  Escaneando initrd con lsinitramfs..."
        while IFS= read -r rel; do
            rel="${rel#./}"
            case "$(basename "$rel")" in
                bgrt-fallback.png)
                    mkdir -p "${overlay_dir}/$(dirname "$rel")"
                    cp "${bgrt_png}" "${overlay_dir}/${rel}"
                    log "  bgrt-fallback.png → ${rel}"
                    found_bgrt=1
                    ;;
                watermark.png)
                    mkdir -p "${overlay_dir}/$(dirname "$rel")"
                    cp "${watermark_png}" "${overlay_dir}/${rel}"
                    log "  watermark.png → ${rel}"
                    found_watermark=1
                    ;;
            esac
        done < <(lsinitramfs "${initrd_path}" 2>/dev/null | grep '\.png$' || true)
    fi

    # Fallback: rutas conocidas de Ubuntu 24.04+/26.04
    # 2-SetupSOdesdeLiveCD.sh copia bgrt-fallback.png a ambos directorios (spinner y bgrt)
    if [[ "$found_bgrt" -eq 0 ]]; then
        [[ "$found_bgrt" -eq 0 ]] && warn "  lsinitramfs no detectó bgrt-fallback.png → usando rutas por defecto"
        for rel in \
            "usr/share/plymouth/themes/bgrt/bgrt-fallback.png" \
            "usr/share/plymouth/themes/spinner/bgrt-fallback.png"; do
            mkdir -p "${overlay_dir}/$(dirname "$rel")"
            cp "${bgrt_png}" "${overlay_dir}/${rel}"
            log "  bgrt-fallback.png → ${rel} (ruta por defecto)"
        done
    fi
    if [[ "$found_watermark" -eq 0 ]]; then
        local wm_rel="usr/share/plymouth/themes/spinner/watermark.png"
        warn "  lsinitramfs no detectó watermark.png → usando ruta por defecto"
        mkdir -p "${overlay_dir}/$(dirname "$wm_rel")"
        cp "${watermark_png}" "${overlay_dir}/${wm_rel}"
        log "  watermark.png → ${wm_rel} (ruta por defecto)"
    fi

    # Empaquetar como cpio sin comprimir.
    local overlay_cpio="${WORK_DIR}/plymouth_overlay.cpio"
    (cd "${overlay_dir}" && find . | sort | cpio --create --owner 0:0 --format=newc 2>/dev/null) \
        > "${overlay_cpio}"

    # APPEND con gzip: nuestro CPIO va AL FINAL del initrd, comprimido con gzip.
    #
    # Por qué no PREPEND sin comprimir (enfoque anterior, incorrecto):
    #   El kernel procesa los segmentos initrd en orden; el ÚLTIMO sobreescribe duplicados.
    #   Con PREPEND, el initramfs principal (que va después) sobreescribe nuestras
    #   imágenes Plymouth → Plymouth muestra los logos estándar de Ubuntu.
    #
    # Por qué no APPEND sin comprimir:
    #   El kernel encuentra magic CPIO (070701) tras el stream comprimido y lo interpreta
    #   como otro stream comprimido → "invalid magic at start of compressed archive".
    #
    # Con APPEND gzip: el kernel ve magic gzip (1f 8b) → nuevo segmento comprimido válido
    #   → extrae nuestras imágenes DESPUÉS del initramfs principal → nuestros ficheros ganan.
    local overlay_cpio_gz="${WORK_DIR}/plymouth_overlay.cpio.gz"
    gzip -9 -c "${overlay_cpio}" > "${overlay_cpio_gz}"
    local patched_initrd="${WORK_DIR}/initrd_patched"
    cat "${initrd_path}" "${overlay_cpio_gz}" > "${patched_initrd}"
    cp "${patched_initrd}" "${initrd_path}"
    log "Plymouth del Live CD personalizado: overlay gzip ($(du -sh "${overlay_cpio_gz}" | cut -f1)) añadido al final del initrd."
}

# ─────────────────────────────────────────────────────────────────────────────
# 4. CONFIGURAR GRUB PARA ARRANQUE AUTOMÁTICO
# ─────────────────────────────────────────────────────────────────────────────
configure_grub() {
    step "Configurando GRUB para arranque en modo Live CD"
    local grub_cfg="${ISO_DIR}/boot/grub/grub.cfg"

    if [[ ! -f "$grub_cfg" ]]; then
        grub_cfg=$(find "${ISO_DIR}" -name "grub.cfg" | head -1)
        [[ -z "$grub_cfg" ]] && err "No se encontró grub.cfg en la ISO."
    fi

    cp "$grub_cfg" "${grub_cfg}.orig"
    # locale=es_ES.UTF-8  → casper carga automaticamente las capas *.es.squashfs
    # keyboard-configuration/layoutcode=es → teclado español desde el arranque
    # console-setup/layoutcode=es          → idem para la consola de texto
    cat > "$grub_cfg" << 'GRUBEOF'
set default=0
set timeout=5
set timeout_style=hidden

menuentry "Instalar Ubuntu Personalizado (IAC-IESMHP)" {
    linux   /casper/vmlinuz  boot=casper quiet splash locale=es_ES.UTF-8 keyboard-configuration/layoutcode=es console-setup/layoutcode=es ---
    initrd  /casper/initrd
}
menuentry "Probar Ubuntu en Espanol (Live)" {
    linux   /casper/vmlinuz  boot=casper quiet splash locale=es_ES.UTF-8 keyboard-configuration/layoutcode=es console-setup/layoutcode=es ---
    initrd  /casper/initrd
}
# fwsetup solo existe en GRUB EFI: en BIOS (grub_platform=pc) no se muestra.
if [ "$grub_platform" = "efi" ]; then
menuentry 'UEFI Firmware Settings' {
    fwsetup
}
fi
GRUBEOF
    log "GRUB configurado: locale=es_ES.UTF-8, teclado español (mismo grub.cfg en BIOS y UEFI)."
}

# ─────────────────────────────────────────────────────────────────────────────
# 5. ARRANQUE BIOS/LEGACY (se CONSERVA desde v1.7)
# ─────────────────────────────────────────────────────────────────────────────
# Antes se borraba (isolinux/, boot/grub/i386-pc/) y la ISO era solo UEFI. Ahora
# se conserva el GRUB i386-pc de la ISO oficial para que el modo RDP funcione en
# placas configuradas en BIOS/Legacy; la distinción UEFI/BIOS la hace
# 0b-Github.sh en el selector de modo (BIOS → solo RDP).
# Aquí solo se copia el código de arranque MBR de la ISO de origen (los 432
# primeros bytes, como hace la propia ISO de Ubuntu con --grub2-mbr), para que
# la imagen grabada en USB arranque también en BIOS.
BIOS_BOOT=false
prepare_bios_boot() {
    step "Preparando arranque BIOS/Legacy (además de UEFI)"
    BIOS_MBR_FILE="${WORK_DIR}/mbr.img"
    BIOS_ELTORITO="boot/grub/i386-pc/eltorito.img"

    # isolinux/ no se usa en 26.04 (el BIOS lo hace GRUB i386-pc).
    [[ -d "${ISO_DIR}/isolinux" ]] && rm -rf "${ISO_DIR}/isolinux" && log "  isolinux/ eliminado (no se usa)"
    # El catálogo El Torito lo regenera xorriso (-c); si queda el extraído choca.
    rm -f "${ISO_DIR}/boot.catalog"

    if [[ ! -f "${ISO_DIR}/${BIOS_ELTORITO}" ]]; then
        warn "La ISO de origen no trae ${BIOS_ELTORITO}: la ISO resultante será SOLO UEFI."
        return 0
    fi
    if ! dd if="$SOURCE_ISO" of="$BIOS_MBR_FILE" bs=1 count=432 status=none 2>/dev/null \
       || [[ $(stat -c %s "$BIOS_MBR_FILE" 2>/dev/null || echo 0) -ne 432 ]]; then
        warn "No se pudo leer el MBR de la ISO de origen: la ISO resultante será SOLO UEFI."
        return 0
    fi
    BIOS_BOOT=true
    log "  GRUB BIOS conservado (${BIOS_ELTORITO}) + MBR híbrido de la ISO de origen."
}

# ─────────────────────────────────────────────────────────────────────────────
# 6. OBTENER PARÁMETROS EFI (VERSIÓN ROBUSTA sfdisk)
# ─────────────────────────────────────────────────────────────────────────────
get_efi_boot_params() {
    step "Leyendo parámetros EFI de la ISO original"
    EFI_PARAMS=$(xorriso -indev "$SOURCE_ISO" -report_el_torito as_mkisofs 2>/dev/null || true)
    EFI_IMG_PATH=$(echo "$EFI_PARAMS" | grep -oP '(?<=-e\s|--efi-boot\s|--interval:appended_partition)\S+' | head -1 || true)

    USE_APPENDED_PARTITION=false
    if echo "$EFI_PARAMS" | grep -q "appended_partition"; then
        USE_APPENDED_PARTITION=true
    fi

    if xorriso -osirrox on -indev "$SOURCE_ISO" -extract /boot/grub/efi.img "${WORK_DIR}/efi.img" 2>/dev/null; then
        EFI_IMG_FILE="${WORK_DIR}/efi.img"
        log "efi.img extraído exitosamente desde la ruta interna."
    else
        local appended_file
        appended_file=$(echo "$EFI_PARAMS" | grep -oP '(?<=-append_partition 2 [a-f0-9-]+ )\S+' | head -1 || true)

        if [[ -n "$appended_file" ]] && xorriso -osirrox on -indev "$SOURCE_ISO" -extract "$appended_file" "${WORK_DIR}/efi.img" 2>/dev/null; then
            EFI_IMG_FILE="${WORK_DIR}/efi.img"
            log "Partición adjunta EFI extraída exitosamente con xorriso."
        else
            warn "xorriso falló. Extrayendo sectores a bajo nivel con sfdisk+dd..."
            local part_info
            part_info=$(sfdisk -d "$SOURCE_ISO" 2>/dev/null | grep -i -E 'type=ef|type=C12A7328' | head -1)

            if [[ -n "$part_info" ]]; then
                local efi_start efi_size
                efi_start=$(echo "$part_info" | grep -oP 'start=\s*\K[0-9]+')
                efi_size=$(echo "$part_info" | grep -oP 'size=\s*\K[0-9]+')

                if [[ -n "$efi_start" ]] && [[ -n "$efi_size" ]]; then
                    dd if="$SOURCE_ISO" of="${WORK_DIR}/efi.img" bs=512 skip="$efi_start" count="$efi_size" 2>/dev/null
                    EFI_IMG_FILE="${WORK_DIR}/efi.img"
                    log "EFI extraído vía sfdisk+dd (Inicio: ${efi_start}, Sectores: ${efi_size})."
                else
                    err "sfdisk localizó la partición pero no se pudieron calcular los sectores."
                fi
            else
                err "sfdisk no pudo encontrar ninguna partición EFI en la ISO de origen."
            fi
        fi
    fi
}

# ─────────────────────────────────────────────────────────────────────────────
# 7. REEMPAQUETAR ISO UEFI
# ─────────────────────────────────────────────────────────────────────────────
repack_iso() {
    step "Reempaquetando ISO $([[ "$BIOS_BOOT" == "true" ]] && echo 'BIOS+UEFI' || echo 'UEFI') → ${OUTPUT_ISO}"
    [[ -f "$OUTPUT_ISO" ]] && rm -f "$OUTPUT_ISO"

    # Opciones BIOS (mismas que la ISO oficial de Ubuntu, ver
    # «xorriso -report_el_torito as_mkisofs»): MBR de GRUB + El Torito i386-pc.
    # Van ANTES de -eltorito-alt-boot; la entrada EFI va después.
    local -a bios_mbr=() bios_eltorito=() alt_boot=()
    if [[ "$BIOS_BOOT" == "true" ]]; then
        bios_mbr=(--grub2-mbr "${BIOS_MBR_FILE}" --protective-msdos-label
                  -partition_cyl_align off --mbr-force-bootable
                  -iso_mbr_part_type a2a0d0ebe5b9334487c068b6b72699c7)
        bios_eltorito=(-c /boot.catalog -b "/${BIOS_ELTORITO}" -no-emul-boot
                       -boot-load-size 4 -boot-info-table --grub2-boot-info)
        alt_boot=(-eltorito-alt-boot)
    fi

    if [[ "$USE_APPENDED_PARTITION" == "true" ]]; then
        local EFI_PART_TYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
        xorriso -as mkisofs -r -V "UBUNTU_CUSTOM_DESKTOP" -o "${OUTPUT_ISO}" \
            --no-pad -J --joliet-long -rational-rock -partition_offset 16 \
            "${bios_mbr[@]}" \
            -appended_part_as_gpt -append_partition 2 "${EFI_PART_TYPE}" "${EFI_IMG_FILE}" \
            "${bios_eltorito[@]}" "${alt_boot[@]}" \
            -e "--interval:appended_partition_2:::" -no-emul-boot "${ISO_DIR}" \
        || err "Fallo en xorriso (modo GPT)."
    else
        local efi_rel
        efi_rel=$(realpath --relative-to="${ISO_DIR}" "${ISO_DIR}/boot/grub/efi.img" 2>/dev/null || echo "boot/grub/efi.img")
        xorriso -as mkisofs -r -V "UBUNTU_CUSTOM_DESKTOP" -o "${OUTPUT_ISO}" \
            --no-pad -J --joliet-long -rational-rock \
            "${bios_mbr[@]}" "${bios_eltorito[@]}" "${alt_boot[@]}" \
            -e "${efi_rel}" -no-emul-boot \
            -boot-load-size 4 -boot-info-table --efi-boot "${efi_rel}" \
            -efi-boot-part --efi-boot-image "${ISO_DIR}" \
        || err "Fallo en xorriso (modo El Torito)."
    fi

    log "ISO completada: ${OUTPUT_ISO} ($(du -sh "${OUTPUT_ISO}" | cut -f1))"
    log "Arranque de la ISO:"
    xorriso -indev "${OUTPUT_ISO}" -report_el_torito plain 2>/dev/null \
        | grep -E '^El Torito boot img' | sed 's/^/    /' || true
}

# ─────────────────────────────────────────────────────────────────────────────
# MAIN
# ─────────────────────────────────────────────────────────────────────────────
main() {
    check_root
    check_deps
    check_inputs
    extract_iso
    customize_squashfs
    # customize_plymouth_initrd  # desactivado: el gzip-append degrada Plymouth a modo texto
    configure_grub
    prepare_bios_boot
    get_efi_boot_params
    repack_iso

    echo -e "${GREEN}✓ ISO Desktop lista: ${OUTPUT_ISO}${NC}"
}

main "$@"