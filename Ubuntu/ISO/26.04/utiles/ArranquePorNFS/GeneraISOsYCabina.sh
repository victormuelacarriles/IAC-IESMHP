#!/usr/bin/env bash
# =============================================================================
#  GeneraISOsYCabina.sh  —  ISO completa + cabina NFS + ISO de arranque por red
#
#  Automatiza la receta «Pasos ISO + arranque por red + Ventoy (desde SMRD-18).md»
#  (probada el 2026-12-01), en un solo comando:
#
#    1. Genera la ISO IESMHP completa con 0a-CreaISO.sh  (~6 GB).
#    2. Vuelca su CONTENIDO a la cabina NFS (rsync --delete, con las
#       comprobaciones que evitan vaciar la cabina si la ISO no se montó) y,
#       si ESTE equipo exporta NFS_LOCAL (configura-nfs-iabdXX.sh), también ahí.
#       Si la cabina no responde, avisa, sigue con lo demás y termina con error:
#       cuando vuelva, repetir con --sin-iso.
#    3. Prepara ~/usb-nfs con el cargador UEFI + kernel + initrd de ESA ISO y
#       genera la ISO pequeña de arranque por red (~120 MB).
#    4. Comprueba que kernel e initrd son idénticos en la ISO de red, la ISO
#       IESMHP y la cabina (si no, el kernel no encontraría sus módulos).
#
#  Uso (como root, desde el equipo de desarrollo, p. ej. SMRD-18):
#    sudo ./GeneraISOsYCabina.sh              # todo
#    sudo ./GeneraISOsYCabina.sh --sin-iso    # reusa la ISO IESMHP ya generada
#    sudo ./GeneraISOsYCabina.sh --sin-cabina # no toca la cabina (solo ISOs)
#    sudo ./GeneraISOsYCabina.sh --forzar     # aunque haya cambios sin subir
#    ./GeneraISOsYCabina.sh --help
#
#  Rutas por defecto (se cambian con variables de entorno, p. ej.
#  sudo NFS=10.0.72.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP ./GeneraISOsYCabina.sh):
#    ISO_BASE    ~/Descargas/ubuntu-26.04*-desktop-amd64.iso (la más reciente)
#    ISO_IES     ~/Descargas/mi-ubuntu.iso
#    NFS         10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP (cabina SMRV)
#    NFS_LOCAL   /srv/LiveCDs/Ubuntu26.04-IESMHP (solo si este equipo la exporta)
#    USBNFS      ~/usb-nfs
#    ISO_RED     ~/Descargas/InstalacionDesdeRed-AAAAMMDD.iso (sin tilde, por Ventoy)
#  (~ = home del usuario que hace sudo, no /root.)
#  La 1ª entrada del menú de la ISO de red es IABD-16
#  (10.0.72.136:/srv/LiveCDs/Ubuntu26.04-IESMHP). Para poblar ESA cabina se usa
#  configura-nfs-iabdXX.sh EN ESE equipo, que copia la imagen del NAS del aula por
#  la red local (rápido); este script NO vuelca a IABD-16 (sería por la red entre
#  aulas, lento).
#
#  Herramienta MANUAL del operador: fuera de la cadena automática. Log en
#  /var/log/IAC-IESMHP/GeneraISOsYCabina.log.
# =============================================================================
set -euo pipefail

VERSIONSCRIPT="1.5-20261223"   # 1.5: copia también a la carpeta NFS de este equipo, si la exporta; si la cabina no responde, avisa y sigue con lo demás; 1.4: 1ª entrada del menú = IABD-16 (10.0.72.136); el servidor NFS se prepara con configura-nfs-iabdXX.sh; 1.3: revertido --iabd18 (volcar desde aquí era lento; ahora lo hace configura-nfs-iabdXX.sh copiando del NAS del aula por red local); 1.1: ISO de red también en BIOS (solo modo RDP); quita el bloque «halt» del grub.cfg antiguo

# ── Ayuda ────────────────────────────────────────────────────────────────────
ayuda() { sed -n '3,/^# =====/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0; }

SIN_ISO=0; SIN_CABINA=0; FORZAR=0
for a in "$@"; do
    case "$a" in
        --sin-iso)    SIN_ISO=1 ;;
        --sin-cabina) SIN_CABINA=1 ;;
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
NFS_LOCAL="${NFS_LOCAL:-/srv/LiveCDs/Ubuntu26.04-IESMHP}"
if [[ $SIN_CABINA -eq 1 || ! -d "$NFS_LOCAL" ]] \
    || ! exportfs -v 2>/dev/null | grep -qE "^${NFS_LOCAL}([[:space:]]|\$)"; then
    NFS_LOCAL=""
fi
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
CABINA_PENDIENTE=0
echo -e "${NEGRITA}=== GeneraISOsYCabina.sh (vs$VERSIONSCRIPT) — $(date) ===${NC}"
echo "  Repo     : $REPO"
echo "  ISO base : ${ISO_BASE:-<no encontrada>}"
echo "  ISO IES  : $ISO_IES$([[ $SIN_ISO -eq 1 ]] && echo '  (se reusa)')"
echo "  Cabina   : $NFS$([[ $SIN_CABINA -eq 1 ]] && echo '  (no se toca)')"
echo "  NFS local: ${NFS_LOCAL:-<no se copia>}"
echo "  usb-nfs  : $USBNFS"
echo "  ISO red  : $ISO_RED"

# ── Montajes temporales: se desmontan pase lo que pase ───────────────────────
MNT_ISO=""; MNT_NAS=""
limpiar() {
    [[ -n "$MNT_NAS" ]] && { umount "$MNT_NAS" 2>/dev/null || umount -l "$MNT_NAS" 2>/dev/null; rmdir "$MNT_NAS" 2>/dev/null; }
    [[ -n "$MNT_ISO" ]] && { umount "$MNT_ISO" 2>/dev/null || umount -l "$MNT_ISO" 2>/dev/null; rmdir "$MNT_ISO" 2>/dev/null; }
    return 0
}
trap limpiar EXIT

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
    # Con el servidor apagado, mount tardaría minutos: se mira antes el puerto.
    MNT_NAS="$(mktemp -d /tmp/cabina.XXXXXX)"
    if ! timeout 5 bash -c "exec 3<>/dev/tcp/${NFS%%:*}/2049" 2>/dev/null \
        || ! timeout 60 mount -t nfs -o rw,vers=3 "$NFS" "$MNT_NAS"; then
        rmdir "$MNT_NAS" 2>/dev/null || true
        MNT_NAS=""; CABINA_PENDIENTE=1
        aviso "No se puede montar la cabina $NFS (¿apagada o sin ruta?): NO se ha actualizado."
    # ⚠ rsync lleva --delete: SOLO si las dos cosas están montadas y la ISO tiene casper/.
    elif findmnt "$MNT_ISO" >/dev/null && findmnt "$MNT_NAS" >/dev/null \
       && [[ -f "$MNT_ISO/casper/vmlinuz" && -f "$MNT_ISO/.disk/info" ]]; then
        echo "  Antes en la cabina: $(cat "$MNT_NAS/.disk/info" 2>/dev/null || echo '<vacía>')"
        rsync -a --delete --info=progress2 "$MNT_ISO/" "$MNT_NAS/" || fallo "rsync a la cabina falló."
        sync
        ok "Cabina actualizada: $(cat "$MNT_NAS/.disk/info")"
    else
        fallo "NO COPIO: algún montaje no está bien (protección contra vaciar la cabina)."
    fi
fi
if [[ -n "$NFS_LOCAL" ]]; then
    findmnt "$MNT_ISO" >/dev/null && [[ -f "$MNT_ISO/casper/vmlinuz" && -f "$MNT_ISO/.disk/info" ]] \
        || fallo "NO COPIO a $NFS_LOCAL: la ISO no está bien montada."
    rsync -a --delete --info=progress2 "$MNT_ISO/" "$NFS_LOCAL/" || fallo "rsync a $NFS_LOCAL falló."
    sync
    ok "Carpeta NFS de este equipo actualizada: $NFS_LOCAL"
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

menuentry "Desde IABD-16 (10.0.72.136:/srv/LiveCDs/Ubuntu26.04-IESMHP)" {
  linux /live/img1/vmlinuz boot=casper netboot=nfs nfsroot=10.0.72.136:/srv/LiveCDs/Ubuntu26.04-IESMHP ip=dhcp quiet splash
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
for destino in "$MNT_NAS" "$NFS_LOCAL"; do
    [[ -n "$destino" ]] || continue
    nombre="$NFS"; [[ "$destino" == "$NFS_LOCAL" ]] && nombre="$NFS_LOCAL"
    MAL=0
    for f in vmlinuz initrd; do
        cmp -s "$MNT_ISO/casper/$f" "$destino/casper/$f" || { aviso "$f distinto en $nombre"; MAL=1; }
    done
    for sq in "$MNT_ISO"/casper/*.squashfs; do
        n="$(basename "$sq")"
        [[ "$(stat -c %s "$sq")" == "$(stat -c %s "$destino/casper/$n" 2>/dev/null)" ]] \
            || { aviso "squashfs $n: tamaño distinto en $nombre"; MAL=1; }
    done
    if [[ $MAL -eq 0 ]]; then ok "$nombre: kernel, initrd y squashfs coinciden con la ISO"; else COHERENTE=0; fi
done

# ═════════════════════════════════════════════════════════════════════════════
paso "Resumen ($(( (SECONDS-T0)/60 )) min $(( (SECONDS-T0)%60 )) s)"
# ═════════════════════════════════════════════════════════════════════════════
echo "  ISO completa : $ISO_IES ($(du -h "$ISO_IES" | cut -f1))"
[[ $SIN_CABINA -eq 0 ]] && echo "  Cabina       : $NFS$([[ $CABINA_PENDIENTE -eq 1 ]] && echo '  ← PENDIENTE')"
[[ -n "$NFS_LOCAL" ]] && echo "  NFS local    : $NFS_LOCAL"
echo "  ISO de red   : $ISO_RED ($(du -h "$ISO_RED" | cut -f1))"
echo "  Log          : $LOG"
if [[ $CABINA_PENDIENTE -eq 1 ]]; then
    aviso "Falta la cabina $NFS. Cuando responda: sudo $0 --sin-iso"
    exit 1
elif [[ $COHERENTE -eq 1 ]]; then
    ok "Todo coherente. Prueba en VM: UEFI + red en BRIDGED (nunca NAT)."
else
    aviso "Hay diferencias: la ISO de red podría no arrancar contra esa cabina."
    exit 1
fi
