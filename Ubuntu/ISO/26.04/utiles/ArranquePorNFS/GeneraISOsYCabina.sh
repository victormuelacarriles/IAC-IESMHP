#!/usr/bin/env bash
# =============================================================================
#  GeneraISOsYCabina.sh  —  ISO completa + cabina NFS + ISO de arranque por red
#
#  Automatiza la receta «Pasos ISO + arranque por red + Ventoy (desde SMRD-18).md»
#  (probada el 2026-12-01), en un solo comando:
#
#    1. Genera la ISO IESMHP completa con 0a-CreaISO.sh  (~6 GB).
#    2. Vuelca su CONTENIDO a la cabina NFS (rsync --delete, con las
#       comprobaciones que evitan vaciar la cabina si la ISO no se montó).
#    3. Prepara ~/usb-nfs con el cargador UEFI + kernel + initrd de ESA ISO y
#       genera la ISO pequeña de arranque por red (~120 MB).
#    4. Comprueba que kernel e initrd son idénticos en la ISO de red, la ISO
#       IESMHP y la cabina (si no, el kernel no encontraría sus módulos).
#
#  Uso (como root, desde el equipo de desarrollo, p. ej. SMRD-18):
#    sudo ./GeneraISOsYCabina.sh              # todo
#    sudo ./GeneraISOsYCabina.sh --sin-iso    # reusa la ISO IESMHP ya generada
#    sudo ./GeneraISOsYCabina.sh --sin-cabina # no toca la cabina (solo ISOs)
#    sudo ./GeneraISOsYCabina.sh --iabd18     # vuelca TAMBIÉN a la cabina de IABD-18
#    sudo ./GeneraISOsYCabina.sh --forzar     # aunque haya cambios sin subir
#    ./GeneraISOsYCabina.sh --help
#
#  Rutas por defecto (se cambian con variables de entorno, p. ej.
#  sudo NFS=10.0.72.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP ./GeneraISOsYCabina.sh):
#    ISO_BASE    ~/Descargas/ubuntu-26.04*-desktop-amd64.iso (la más reciente)
#    ISO_IES     ~/Descargas/mi-ubuntu.iso
#    NFS         10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP (cabina SMRV)
#    NFS_IABD18  10.0.72.138:/srv/LiveCDs/Ubuntu26.04-IESMHP  (cabina IABD-18, solo con --iabd18)
#    USBNFS      ~/usb-nfs
#    ISO_RED     ~/Descargas/InstalacionDesdeRed-AAAAMMDD.iso (sin tilde, por Ventoy)
#  (~ = home del usuario que hace sudo, no /root.)
#  Para preparar IABD-18 como servidor NFS de ese recurso: configura-nfs-iabd18.sh
#  (en esta misma carpeta), que se ejecuta EN IABD-18.
#
#  Herramienta MANUAL del operador: fuera de la cadena automática. Log en
#  /var/log/IAC-IESMHP/GeneraISOsYCabina.log.
# =============================================================================
set -euo pipefail

VERSIONSCRIPT="1.2-20261215"   # 1.2: --iabd18 (vuelca también a la cabina de IABD-18); 1ª entrada del menú = IABD-18; 1.1: ISO de red también en BIOS (solo modo RDP); quita el bloque «halt» del grub.cfg antiguo

# ── Ayuda ────────────────────────────────────────────────────────────────────
ayuda() { sed -n '3,/^# =====/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0; }

SIN_ISO=0; SIN_CABINA=0; FORZAR=0; IABD18=0
for a in "$@"; do
    case "$a" in
        --sin-iso)    SIN_ISO=1 ;;
        --sin-cabina) SIN_CABINA=1 ;;
        --iabd18)     IABD18=1 ;;
        --forzar|-f)  FORZAR=1 ;;
        -h|--help|--ayuda|-\?) ayuda ;;
        *) echo "Opción desconocida: $a (ver --help)" >&2; exit 2 ;;
    esac
done

[[ $EUID -eq 0 ]] || { echo "Hay que ejecutarlo como root: sudo $0 $*" >&2; exit 1; }

# ── Rutas ────────────────────────────────────────────────────────────────────
_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$_DIR/../../../../.." && pwd)"                 # raíz del repo
DIR_ISO="$REPO/Ubuntu/ISO/26.04"
CREA_ISO_RED="$_DIR/iso arranque por nfs/crea-iso-arranque-nfs.sh"

# Usuario «dueño» de Descargas/usb-nfs: el que hizo sudo o, desde una shell de
# root (sudo -i, sin SUDO_USER), el dueño del repo. Nunca /root por defecto.
USUARIO="${SUDO_USER:-}"
[[ -z "$USUARIO" || "$USUARIO" == "root" ]] && USUARIO="$(stat -c %U "$REPO")"
HOME_U="$(getent passwd "$USUARIO" | cut -d: -f6)"
[[ -n "$HOME_U" && -d "$HOME_U" ]] || { echo "No encuentro el home de '$USUARIO'." >&2; exit 1; }
DESCARGAS="$HOME_U/Descargas"

if [[ -z "${ISO_BASE:-}" ]]; then
    ISO_BASE="$(ls -1t "$DESCARGAS"/ubuntu-26.04*-desktop-amd64.iso 2>/dev/null | head -n1 || true)"
fi
ISO_IES="${ISO_IES:-$DESCARGAS/mi-ubuntu.iso}"
NFS="${NFS:-10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP}"
NFS_IABD18="${NFS_IABD18:-10.0.72.138:/srv/LiveCDs/Ubuntu26.04-IESMHP}"
USBNFS="${USBNFS:-$HOME_U/usb-nfs}"
if [[ -z "${ISO_RED:-}" ]]; then
    ISO_RED="$DESCARGAS/InstalacionDesdeRed-$(date +%Y%m%d).iso"
    # Ya hay una de hoy: no se pisa, se añade la hora.
    [[ -e "$ISO_RED" ]] && ISO_RED="$DESCARGAS/InstalacionDesdeRed-$(date +%Y%m%d-%H%M).iso"
fi

# ── Log y mensajes ───────────────────────────────────────────────────────────
LOG="/var/log/IAC-IESMHP/GeneraISOsYCabina.log"
mkdir -p "$(dirname "$LOG")"
exec > >(tee -a "$LOG") 2>&1
VERDE='\033[0;32m'; AMARILLO='\033[1;33m'; ROJO='\033[0;31m'; NEGRITA='\033[1m'; NC='\033[0m'
paso() { echo -e "\n${NEGRITA}══ $* ══${NC}"; }
ok()   { echo -e "${VERDE}[OK]${NC} $*"; }
aviso(){ echo -e "${AMARILLO}[!]${NC} $*"; }
fallo(){ echo -e "${ROJO}[ERROR]${NC} $*"; exit 1; }

T0=$SECONDS
echo -e "${NEGRITA}=== GeneraISOsYCabina.sh (vs$VERSIONSCRIPT) — $(date) ===${NC}"
echo "  Repo     : $REPO"
echo "  ISO base : ${ISO_BASE:-<no encontrada>}"
echo "  ISO IES  : $ISO_IES$([[ $SIN_ISO -eq 1 ]] && echo '  (se reusa)')"
echo "  Cabina   : $NFS$([[ $SIN_CABINA -eq 1 ]] && echo '  (no se toca)')"
[[ $IABD18 -eq 1 ]] && echo "  Cabina 2 : $NFS_IABD18  (IABD-18, --iabd18)"
echo "  usb-nfs  : $USBNFS"
echo "  ISO red  : $ISO_RED"

# ── Montajes temporales: se desmontan pase lo que pase ───────────────────────
MNT_ISO=""; MNT_NAS=""; MNT_NAS2=""
limpiar() {
    [[ -n "$MNT_NAS2" ]] && { umount "$MNT_NAS2" 2>/dev/null || umount -l "$MNT_NAS2" 2>/dev/null; rmdir "$MNT_NAS2" 2>/dev/null; }
    [[ -n "$MNT_NAS" ]] && { umount "$MNT_NAS" 2>/dev/null || umount -l "$MNT_NAS" 2>/dev/null; rmdir "$MNT_NAS" 2>/dev/null; }
    [[ -n "$MNT_ISO" ]] && { umount "$MNT_ISO" 2>/dev/null || umount -l "$MNT_ISO" 2>/dev/null; rmdir "$MNT_ISO" 2>/dev/null; }
    return 0
}
trap limpiar EXIT

# rsync -a --delete PROTEGIDO: copia $1 (ISO montada) → $2 (cabina montada) SOLO
# si las dos están montadas y la ISO tiene casper/.disk (evita vaciar la cabina
# si algún montaje falló, bug del 2026-11-30). Devuelve 0 OK, 1 rsync falló,
# 2 protección (algún montaje mal).
rsync_protegido() {
    local orig="$1" dest="$2"
    findmnt "$orig" >/dev/null && findmnt "$dest" >/dev/null \
        && [[ -f "$orig/casper/vmlinuz" && -f "$orig/.disk/info" ]] || return 2
    echo "  Antes en el destino: $(cat "$dest/.disk/info" 2>/dev/null || echo '<vacía>')"
    rsync -a --delete --info=progress2 "$orig/" "$dest/" || return 1
    sync
}

# ═════════════════════════════════════════════════════════════════════════════
paso "0. Comprobaciones previas"
# ═════════════════════════════════════════════════════════════════════════════
FALTAN=()
for c in xorriso mksquashfs sgdisk mkfs.vfat mmd mcopy grub-mkimage rsync mount.nfs md5sum; do
    command -v "$c" >/dev/null 2>&1 || FALTAN+=("$c")
done
if (( ${#FALTAN[@]} )); then
    fallo "Faltan comandos: ${FALTAN[*]}
  sudo apt install -y xorriso mtools squashfs-tools gdisk dosfstools grub-pc-bin grub-common nfs-common rsync"
fi
[[ -x "$DIR_ISO/0a-CreaISO.sh" || $SIN_ISO -eq 1 ]] || fallo "No existe $DIR_ISO/0a-CreaISO.sh"
[[ -f "$CREA_ISO_RED" ]] || fallo "No existe $CREA_ISO_RED"
if [[ $SIN_ISO -eq 0 ]]; then
    [[ -n "${ISO_BASE:-}" && -f "$ISO_BASE" ]] \
        || fallo "No encuentro la ISO oficial de Ubuntu en $DESCARGAS (o ISO_BASE=...)."
else
    [[ -f "$ISO_IES" ]] || fallo "--sin-iso: no existe $ISO_IES"
fi

# El Live clona GitHub al arrancar: lo que no esté subido NO estará en la imagen.
# Solo lectura de git (como root en un repo de otro usuario: safe.directory).
GIT=(git -c safe.directory="$REPO" -C "$REPO")
if "${GIT[@]}" rev-parse --git-dir >/dev/null 2>&1; then
    SUCIO="$("${GIT[@]}" status --porcelain 2>/dev/null | grep -v '^??' || true)"
    ADELANTE="$("${GIT[@]}" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)"
    if [[ -n "$SUCIO" || "$ADELANTE" != "0" ]]; then
        aviso "El repo tiene cambios SIN SUBIR a GitHub:"
        [[ -n "$SUCIO" ]] && echo "$SUCIO" | sed 's/^/      /'
        [[ "$ADELANTE" != "0" ]] && echo "      ($ADELANTE commit(s) sin push)"
        aviso "La ISO lleva 0b/1b/1d/1e/comun.sh de esta copia, pero el Live clona GitHub."
        [[ $FORZAR -eq 1 ]] || fallo "Haz commit + push antes (o usa --forzar)."
        aviso "--forzar: sigo igualmente."
    else
        ok "Repo sin cambios pendientes de subir ($("${GIT[@]}" log -1 --format='%h %s' | cut -c1-70))."
    fi
fi

# ═════════════════════════════════════════════════════════════════════════════
paso "1. ISO de instalación IESMHP"
# ═════════════════════════════════════════════════════════════════════════════
if [[ $SIN_ISO -eq 1 ]]; then
    ok "Se reusa $ISO_IES ($(du -h "$ISO_IES" | cut -f1), $(date -r "$ISO_IES" '+%F %H:%M'))."
else
    ( cd "$DIR_ISO" && ./0a-CreaISO.sh "$ISO_BASE" 0b-Github.sh "$ISO_IES" ) \
        || fallo "0a-CreaISO.sh falló (ver su salida arriba)."
    [[ -s "$ISO_IES" ]] || fallo "0a-CreaISO.sh no dejó $ISO_IES"
    chown "$USUARIO": "$ISO_IES" 2>/dev/null || true
    ok "ISO generada: $ISO_IES ($(du -h "$ISO_IES" | cut -f1))."
fi

MNT_ISO="$(mktemp -d /tmp/iso-ies.XXXXXX)"
mount -o loop,ro "$ISO_IES" "$MNT_ISO" || fallo "No se pudo montar $ISO_IES"
findmnt "$MNT_ISO" >/dev/null && [[ -f "$MNT_ISO/casper/vmlinuz" && -f "$MNT_ISO/.disk/info" ]] \
    || fallo "La ISO montada no tiene casper/vmlinuz o .disk/info."
ok "ISO montada en $MNT_ISO — $(cat "$MNT_ISO/.disk/info")"

# ═════════════════════════════════════════════════════════════════════════════
paso "2. Volcar el contenido a la cabina NFS"
# ═════════════════════════════════════════════════════════════════════════════
if [[ $SIN_CABINA -eq 1 ]]; then
    aviso "--sin-cabina: no se toca $NFS. Ojo: la ISO de red solo arranca si la cabina tiene ESTA imagen."
else
    MNT_NAS="$(mktemp -d /tmp/cabina.XXXXXX)"
    mount -t nfs -o rw,vers=3 "$NFS" "$MNT_NAS" || fallo "No se pudo montar la cabina $NFS"
    if rsync_protegido "$MNT_ISO" "$MNT_NAS"; then
        ok "Cabina actualizada: $(cat "$MNT_NAS/.disk/info")"
    else
        rc=$?
        [[ $rc -eq 1 ]] && fallo "rsync a la cabina falló." \
            || fallo "NO COPIO: algún montaje no está bien (protección contra vaciar la cabina)."
    fi
fi

# ═════════════════════════════════════════════════════════════════════════════
# 2b. Volcar también a la cabina de IABD-18 (solo con --iabd18)
# ═════════════════════════════════════════════════════════════════════════════
if [[ $IABD18 -eq 1 ]]; then
    paso "2b. Volcar también a la cabina de IABD-18 ($NFS_IABD18)"
    if [[ $SIN_CABINA -eq 1 ]]; then
        aviso "--sin-cabina: tampoco se toca IABD-18."
    else
        MNT_NAS2="$(mktemp -d /tmp/iabd18.XXXXXX)"
        mount -t nfs -o rw,vers=3 "$NFS_IABD18" "$MNT_NAS2" \
            || fallo "No se pudo montar IABD-18 ($NFS_IABD18). ¿Está preparado con configura-nfs-iabd18.sh?"
        if rsync_protegido "$MNT_ISO" "$MNT_NAS2"; then
            ok "IABD-18 actualizado: $(cat "$MNT_NAS2/.disk/info")"
        else
            rc=$?
            [[ $rc -eq 1 ]] && fallo "rsync a IABD-18 falló." \
                || fallo "NO COPIO a IABD-18: algún montaje no está bien (protección)."
        fi
        # Se desmonta ya (el paso 4 de coherencia solo compara la cabina principal).
        umount "$MNT_NAS2" 2>/dev/null || umount -l "$MNT_NAS2" 2>/dev/null || true
        rmdir "$MNT_NAS2" 2>/dev/null || true; MNT_NAS2=""
    fi
fi

# ═════════════════════════════════════════════════════════════════════════════
paso "3. ISO de arranque por red (USB pequeño, UEFI + BIOS)"
# ═════════════════════════════════════════════════════════════════════════════
mkdir -p "$USBNFS"/{EFI/boot,.disk,boot/grub,live/img1}
rm -f "$USBNFS/live/img1/vmlinuz" "$USBNFS/live/img1/initrd"
xorriso -osirrox on -indev "$ISO_IES" \
    -extract /EFI/boot       "$USBNFS/EFI/boot" \
    -extract /.disk/info     "$USBNFS/.disk/info" \
    -extract /casper/vmlinuz "$USBNFS/live/img1/vmlinuz" \
    -extract /casper/initrd  "$USBNFS/live/img1/initrd" 2>&1 | grep -iE "error|fail" || true
chmod -R u+w "$USBNFS"
for f in EFI/boot/bootx64.efi EFI/boot/grubx64.efi .disk/info live/img1/vmlinuz live/img1/initrd; do
    [[ -s "$USBNFS/$f" ]] || fallo "No se extrajo $f de la ISO."
done
# Aviso en BIOS/Legacy (desde 2026-12-14 la ISO de red también arranca en BIOS,
# pero allí el Live solo ofrece el modo RDP). Sin tildes: en BIOS salen como «?».
BLOQUE_BIOS='if [ "$grub_platform" != "efi" ]; then
  echo "Arranque BIOS/Legacy: solo estara disponible el modo RDP."
  echo "Para INSTALAR, active UEFI en la configuracion del equipo."
  sleep 3
fi'
GCFG="$USBNFS/boot/grub/grub.cfg"
if [[ -f "$GCFG" ]]; then
    # grub.cfg antiguo: su bloque «solo UEFI» apaga el equipo en BIOS → se
    # sustituye por el aviso (copia de seguridad al lado).
    if grep -q '^if \[ "\$grub_platform" != "efi" \]' "$GCFG" && grep -q 'halt' "$GCFG"; then
        cp -p "$GCFG" "$GCFG.antes-bios-$(date +%Y%m%d%H%M%S)"
        { printf '%s\n' "$BLOQUE_BIOS"
          sed '/^if \[ "\$grub_platform" != "efi" \]; then$/,/^fi$/d' "$GCFG"; } > "$GCFG.nuevo"
        mv "$GCFG.nuevo" "$GCFG"
        ok "grub.cfg: quitado el bloque que apagaba en BIOS (copia: $GCFG.antes-bios-*)."
    fi
    ok "grub.cfg existente se conserva (default: $(grep -m1 '^set default' "$GCFG" || echo '?'))."
else
    aviso "No hay $GCFG: se crea el de la receta (default=2, NAS SMRV)."
    { printf '%s\n' "$BLOQUE_BIOS"; cat <<'EOF'; } > "$GCFG"

set timeout=10
# 2 = NAS SMRV (10.0.32.253)
set default=2

menuentry "Desde IABD-18 (10.0.72.138:/srv/LiveCDs/Ubuntu26.04-IESMHP)" {
  linux /live/img1/vmlinuz boot=casper netboot=nfs nfsroot=10.0.72.138:/srv/LiveCDs/Ubuntu26.04-IESMHP ip=dhcp quiet splash
  initrd /live/img1/initrd
}
menuentry "Desde NAS IABD (10.0.72.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP)" {
  linux /live/img1/vmlinuz boot=casper netboot=nfs nfsroot=10.0.72.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP ip=dhcp quiet splash
  initrd /live/img1/initrd
}
menuentry "Desde NAS SMRV (10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP)" {
  linux /live/img1/vmlinuz boot=casper netboot=nfs nfsroot=10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP ip=dhcp quiet splash
  initrd /live/img1/initrd
}
menuentry "Desde NAS Centro (10.0.1.100:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP)" {
  linux /live/img1/vmlinuz boot=casper netboot=nfs nfsroot=10.0.1.100:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP ip=dhcp quiet splash
  initrd /live/img1/initrd
}
EOF
fi
chown -R "$USUARIO": "$USBNFS" 2>/dev/null || true

bash "$CREA_ISO_RED" "$USBNFS" "$ISO_RED" || fallo "crea-iso-arranque-nfs.sh falló."
[[ -s "$ISO_RED" ]] || fallo "No se generó $ISO_RED"
chown "$USUARIO": "$ISO_RED" 2>/dev/null || true
ok "ISO de red: $ISO_RED ($(du -h "$ISO_RED" | cut -f1))."

# ═════════════════════════════════════════════════════════════════════════════
paso "4. Coherencia: kernel/initrd iguales en ISO de red, ISO IESMHP y cabina"
# ═════════════════════════════════════════════════════════════════════════════
TMPRED="$(mktemp -d)"
xorriso -osirrox on -indev "$ISO_RED" -extract /live/img1 "$TMPRED/red" >/dev/null 2>&1 || true
COHERENTE=1
for f in vmlinuz initrd; do
    ref="$(md5sum < "$MNT_ISO/casper/$f" | cut -d' ' -f1)"
    red="$(md5sum < "$TMPRED/red/$f" 2>/dev/null | cut -d' ' -f1 || true)"
    nas="—"
    [[ -n "$MNT_NAS" ]] && nas="$(md5sum < "$MNT_NAS/casper/$f" | cut -d' ' -f1)"
    if [[ "$red" == "$ref" && ( "$nas" == "—" || "$nas" == "$ref" ) ]]; then
        ok "$f idéntico (${ref:0:12}…)"
    else
        aviso "$f DISTINTO — ISO IES ${ref:0:12} · ISO red ${red:0:12} · cabina ${nas:0:12}"
        COHERENTE=0
    fi
done
rm -rf "$TMPRED"
if [[ -n "$MNT_NAS" ]]; then
    for sq in "$MNT_ISO"/casper/*.squashfs; do
        n="$(basename "$sq")"
        if [[ "$(stat -c %s "$sq")" == "$(stat -c %s "$MNT_NAS/casper/$n" 2>/dev/null)" ]]; then
            ok "squashfs $n: mismo tamaño en la cabina"
        else
            aviso "squashfs $n: tamaño distinto en la cabina"; COHERENTE=0
        fi
    done
fi

# ═════════════════════════════════════════════════════════════════════════════
paso "Resumen ($(( (SECONDS-T0)/60 )) min $(( (SECONDS-T0)%60 )) s)"
# ═════════════════════════════════════════════════════════════════════════════
echo "  ISO completa : $ISO_IES ($(du -h "$ISO_IES" | cut -f1))"
[[ $SIN_CABINA -eq 0 ]] && echo "  Cabina       : $NFS"
[[ $SIN_CABINA -eq 0 && $IABD18 -eq 1 ]] && echo "  Cabina IABD-18: $NFS_IABD18"
echo "  ISO de red   : $ISO_RED ($(du -h "$ISO_RED" | cut -f1))"
echo "  Log          : $LOG"
if [[ $COHERENTE -eq 1 ]]; then
    ok "Todo coherente. Prueba en VM: UEFI + red en BRIDGED (nunca NAT)."
else
    aviso "Hay diferencias: la ISO de red podría no arrancar contra esa cabina."
    exit 1
fi
