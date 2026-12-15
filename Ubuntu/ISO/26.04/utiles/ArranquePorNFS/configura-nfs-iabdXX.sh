#!/usr/bin/env bash
# =============================================================================
#  configura-nfs-iabdXX.sh  —  prepara ESTE equipo como servidor NFS del Live
#
#  Deja al equipo donde se ejecuta (IABD-16, IABD-18… el que sea) exportando por
#  NFS el recurso /srv/LiveCDs/Ubuntu26.04-IESMHP, que es desde donde arranca por
#  red la 1ª entrada del menú de la ISO de instalación por red (ver
#  GeneraISOsYCabina.sh y el menú grub de ~/usb-nfs). Hoy esa 1ª entrada apunta a
#  IABD-16 (10.0.72.136); el script es general: detecta el NOMBRE del equipo y el
#  AULA por su IP, así que vale para cualquier equipo que se quiera usar de cabina.
#
#  Como ÚLTIMO paso copia la imagen (casper/, .disk/…) DIRECTAMENTE desde el NAS
#  del aula a ese directorio local:
#      aula IABD (10.0.72.x) → NAS 10.0.72.253
#      aula SMRD/SMRV (10.0.32.x) → NAS 10.0.32.253
#      otra               → NAS 10.0.1.100 (Centro)
#  El equipo y su NAS están en la MISMA aula (red rápida), así que es mucho más
#  rápido que volcar desde SMRD-18 por la red entre aulas. Si el NAS no tiene la
#  imagen (o no se puede montar), avisa y deja el recurso como esté (no es fatal).
#
#  ⚠ Se ejecuta EN EL EQUIPO que será cabina, como root:
#      sudo bash configura-nfs-iabdXX.sh
#      sudo bash configura-nfs-iabdXX.sh --sin-copia  # solo exporta, no copia del NAS
#      sudo bash configura-nfs-iabdXX.sh --quitar      # retira la exportación
#
#  Parámetros por variable de entorno (con sus valores por defecto):
#      EXPORT_DIR  /srv/LiveCDs/Ubuntu26.04-IESMHP   (recurso a exportar)
#      RED         10.0.0.0/8                         (red con permiso de montaje)
#      OPCIONES    rw,sync,no_subtree_check,no_root_squash,insecure
#      NFS_ORIGEN  <NAS del aula>:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP
#                  (se autodetecta por el 3er octeto de la IP; se puede forzar)
#  (rw + no_root_squash: para que un volcado con rsync -a conserve propietarios;
#   insecure: para clientes con puerto de origen > 1024, p. ej. una VM en VMware
#   NAT. Los equipos del aula solo leen al arrancar.)
#
#  Idempotente: se puede repetir. Headless: no pregunta nada.
#  Herramienta MANUAL del operador, fuera de la cadena automática.
# =============================================================================
set -euo pipefail

EXPORT_DIR="${EXPORT_DIR:-/srv/LiveCDs/Ubuntu26.04-IESMHP}"
RED="${RED:-10.0.0.0/8}"
OPCIONES="${OPCIONES:-rw,sync,no_subtree_check,no_root_squash,insecure}"
EXPORTS_FILE="/etc/exports.d/iac-live.exports"   # fichero propio (no toca /etc/exports)

VERDE='\033[0;32m'; AMARILLO='\033[1;33m'; ROJO='\033[0;31m'; NC='\033[0m'
ok()    { echo -e "${VERDE}[OK]${NC} $*"; }
aviso() { echo -e "${AMARILLO}[!]${NC} $*"; }
fallo() { echo -e "${ROJO}[ERROR]${NC} $*"; exit 1; }

[[ $EUID -eq 0 ]] || fallo "Hay que ejecutarlo como root: sudo bash $0 $*"

QUITAR=0; SIN_COPIA=0
case "${1:-}" in
    --quitar|--retirar) QUITAR=1 ;;
    --sin-copia)        SIN_COPIA=1 ;;
    "") ;;
    *) fallo "Opción desconocida: $1 (--sin-copia | --quitar)" ;;
esac

# ── Identidad del equipo: nombre y aula (IP) ─────────────────────────────────
EQUIPO="$(hostnamectl --static 2>/dev/null || true)"; EQUIPO="${EQUIPO:-$(hostname)}"
# IPv4 principal del equipo (la de la ruta por defecto); vacía si no hay red.
IP_EQUIPO="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1)"
[[ -n "$IP_EQUIPO" ]] || IP_EQUIPO="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^10\.' | head -n1)"
OCTETO3="$(cut -d. -f3 <<<"${IP_EQUIPO:-}")"
case "$OCTETO3" in
    72) NAS_AULA="10.0.72.253"; AULA="IABD" ;;
    32) NAS_AULA="10.0.32.253"; AULA="SMRD/SMRV" ;;
    *)  NAS_AULA="10.0.1.100";  AULA="Centro (3er octeto '$OCTETO3' desconocido)" ;;
esac
# NFS_ORIGEN: se autodetecta por aula salvo que el operador lo fuerce.
NFS_ORIGEN="${NFS_ORIGEN:-${NAS_AULA}:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP}"
echo "Equipo: ${EQUIPO:-<sin nombre>}  IP: ${IP_EQUIPO:-<sin red>}  Aula: $AULA"
echo "NAS origen de la imagen: $NFS_ORIGEN"

# ── Retirar la exportación ───────────────────────────────────────────────────
if [[ $QUITAR -eq 1 ]]; then
    rm -f "$EXPORTS_FILE"
    exportfs -ra 2>/dev/null || true
    ok "Exportación retirada ($EXPORTS_FILE borrado). El directorio $EXPORT_DIR se conserva."
    exportfs -v 2>/dev/null | grep -F "$EXPORT_DIR" && aviso "Aún aparece: revisa /etc/exports u otros ficheros." || true
    exit 0
fi

# ── 1. Servidor y cliente NFS instalados ─────────────────────────────────────
# nfs-kernel-server (servir) + nfs-common (mount.nfs, para copiar del NAS).
FALTAN=()
command -v exportfs   >/dev/null 2>&1 || FALTAN+=(nfs-kernel-server)
command -v mount.nfs  >/dev/null 2>&1 || FALTAN+=(nfs-common)
command -v rsync      >/dev/null 2>&1 || FALTAN+=(rsync)
if (( ${#FALTAN[@]} )); then
    echo "Instalando: ${FALTAN[*]}..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q </dev/null || aviso "apt-get update falló (¿sin red/proxy?); intento instalar igualmente."
    apt-get install -y -q "${FALTAN[@]}" </dev/null \
        || fallo "No se pudieron instalar: ${FALTAN[*]}"
fi
ok "nfs-kernel-server + nfs-common + rsync disponibles."

# ── 2. Directorio del recurso ────────────────────────────────────────────────
mkdir -p "$EXPORT_DIR"
chmod 755 "$EXPORT_DIR"
ok "Directorio del recurso: $EXPORT_DIR"

# ── 3. Exportación (fichero propio en /etc/exports.d) ────────────────────────
mkdir -p /etc/exports.d
LINEA="$EXPORT_DIR $RED($OPCIONES)"
printf '# IAC-IESMHP — Live de instalación por NFS (configura-nfs-iabdXX.sh)\n%s\n' "$LINEA" > "$EXPORTS_FILE"
ok "Exportación escrita en $EXPORTS_FILE:"
echo "    $LINEA"

# ── 4. Activar y aplicar ─────────────────────────────────────────────────────
systemctl enable --now nfs-kernel-server 2>/dev/null \
    || systemctl enable --now nfs-server 2>/dev/null \
    || fallo "No se pudo activar el servicio NFS."
exportfs -ra || fallo "exportfs -ra falló (revisa la sintaxis de $EXPORTS_FILE)."

# ── 5. Copiar la imagen DESDE el NAS del aula (red local rápida) ─────────────
if [[ $SIN_COPIA -eq 1 ]]; then
    aviso "--sin-copia: no se copia del NAS. Recuerda poblar $EXPORT_DIR."
else
    MNT_ORIG=""
    limpiar() {
        [[ -n "$MNT_ORIG" ]] && { umount "$MNT_ORIG" 2>/dev/null || umount -l "$MNT_ORIG" 2>/dev/null; rmdir "$MNT_ORIG" 2>/dev/null; }
        return 0
    }
    trap limpiar EXIT

    echo "Copiando la imagen desde el NAS $NFS_ORIGEN ..."
    MNT_ORIG="$(mktemp -d /tmp/nas-origen.XXXXXX)"
    if ! mount -t nfs -o ro,vers=3 "$NFS_ORIGEN" "$MNT_ORIG" 2>/dev/null; then
        aviso "No se pudo montar el NAS $NFS_ORIGEN (¿apagado, sin ruta, o imagen aún no volcada?)."
        aviso "El recurso $EXPORT_DIR queda como estaba. Repite el script cuando el NAS tenga la imagen."
    # ⚠ rsync --delete: SOLO si el NAS está montado y TIENE la imagen (casper/.disk).
    elif findmnt "$MNT_ORIG" >/dev/null \
         && [[ -f "$MNT_ORIG/casper/vmlinuz" && -f "$MNT_ORIG/.disk/info" ]]; then
        echo "  Imagen en el NAS  : $(cat "$MNT_ORIG/.disk/info")"
        echo "  Antes en ${EQUIPO:-este equipo} : $(cat "$EXPORT_DIR/.disk/info" 2>/dev/null || echo '<vacío>')"
        if rsync -a --delete --info=progress2 "$MNT_ORIG/" "$EXPORT_DIR/"; then
            sync
            ok "Imagen copiada del NAS a $EXPORT_DIR: $(cat "$EXPORT_DIR/.disk/info")"
        else
            aviso "rsync desde el NAS falló: $EXPORT_DIR puede haber quedado incompleto."
        fi
    else
        aviso "El NAS $NFS_ORIGEN está montado pero NO tiene la imagen (sin casper/vmlinuz o .disk/info)."
        aviso "No copio nada (protección). Vuelca primero la imagen al NAS del aula."
    fi
    limpiar; MNT_ORIG=""; trap - EXIT
fi

# ── 6. Comprobación ──────────────────────────────────────────────────────────
echo
echo "Exportaciones activas:"
exportfs -v | sed 's/^/    /'
if command -v showmount >/dev/null 2>&1; then
    echo "showmount -e localhost:"
    showmount -e localhost | sed 's/^/    /' || aviso "showmount no pudo consultar (¿rpcbind?)."
fi
echo
[[ -f "$EXPORT_DIR/.disk/info" ]] \
    && ok "${EQUIPO:-Este equipo} exporta $EXPORT_DIR con imagen: $(cat "$EXPORT_DIR/.disk/info")" \
    || aviso "${EQUIPO:-Este equipo} exporta $EXPORT_DIR pero está VACÍO (el NAS no tenía imagen)."
[[ -n "$IP_EQUIPO" ]] \
    && echo "  Comprobar desde otro equipo:  showmount -e $IP_EQUIPO" \
    || echo "  Comprobar desde otro equipo:  showmount -e <IP de este equipo>"
