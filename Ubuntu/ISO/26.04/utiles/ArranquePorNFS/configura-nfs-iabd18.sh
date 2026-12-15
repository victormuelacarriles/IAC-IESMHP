#!/usr/bin/env bash
# =============================================================================
#  configura-nfs-iabd18.sh  —  prepara IABD-18 como servidor NFS del Live
#
#  Deja a IABD-18 (10.0.72.138) exportando por NFS el recurso
#  /srv/LiveCDs/Ubuntu26.04-IESMHP, que es desde donde arranca por red la
#  primera entrada del menú de la ISO de instalación por red
#  (ver GeneraISOsYCabina.sh y el menú grub de ~/usb-nfs). El CONTENIDO (la
#  imagen extraída: casper/, .disk/…) lo vuelca luego, desde SMRD-18:
#      sudo ./GeneraISOsYCabina.sh --iabd18
#  Este script solo crea el directorio y lo exporta (queda vacío al principio).
#
#  ⚠ Se ejecuta EN IABD-18, como root:
#      sudo bash configura-nfs-iabd18.sh
#      sudo bash configura-nfs-iabd18.sh --quitar     # retira la exportación
#
#  Parámetros por variable de entorno (con sus valores por defecto):
#      EXPORT_DIR  /srv/LiveCDs/Ubuntu26.04-IESMHP   (recurso a exportar)
#      RED         10.0.0.0/8                         (red con permiso de montaje)
#      OPCIONES    rw,sync,no_subtree_check,no_root_squash,insecure
#  (rw + no_root_squash: para que el volcado con rsync -a desde SMRD-18 conserve
#   propietarios; insecure: para permitir clientes con puerto de origen > 1024,
#   p. ej. una VM en VMware NAT. Los equipos del aula solo leen al arrancar.)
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

QUITAR=0
case "${1:-}" in
    --quitar|--retirar) QUITAR=1 ;;
    "") ;;
    *) fallo "Opción desconocida: $1 (solo --quitar)" ;;
esac

# ── Retirar la exportación ───────────────────────────────────────────────────
if [[ $QUITAR -eq 1 ]]; then
    rm -f "$EXPORTS_FILE"
    exportfs -ra 2>/dev/null || true
    ok "Exportación retirada ($EXPORTS_FILE borrado). El directorio $EXPORT_DIR se conserva."
    exportfs -v 2>/dev/null | grep -F "$EXPORT_DIR" && aviso "Aún aparece: revisa /etc/exports u otros ficheros." || true
    exit 0
fi

# ── 1. Servidor NFS instalado ────────────────────────────────────────────────
if ! dpkg -s nfs-kernel-server >/dev/null 2>&1; then
    echo "Instalando nfs-kernel-server..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q </dev/null || aviso "apt-get update falló (¿sin red/proxy?); intento instalar igualmente."
    apt-get install -y -q nfs-kernel-server </dev/null \
        || fallo "No se pudo instalar nfs-kernel-server."
fi
ok "nfs-kernel-server instalado."

# ── 2. Directorio del recurso ────────────────────────────────────────────────
mkdir -p "$EXPORT_DIR"
chmod 755 "$EXPORT_DIR"
ok "Directorio del recurso: $EXPORT_DIR"
[[ -f "$EXPORT_DIR/.disk/info" ]] \
    && ok "  Ya tiene imagen: $(cat "$EXPORT_DIR/.disk/info")" \
    || aviso "  Está vacío: vuelca la imagen desde SMRD-18 con ./GeneraISOsYCabina.sh --iabd18"

# ── 3. Exportación (fichero propio en /etc/exports.d) ────────────────────────
mkdir -p /etc/exports.d
LINEA="$EXPORT_DIR $RED($OPCIONES)"
printf '# IAC-IESMHP — Live de instalación por NFS (configura-nfs-iabd18.sh)\n%s\n' "$LINEA" > "$EXPORTS_FILE"
ok "Exportación escrita en $EXPORTS_FILE:"
echo "    $LINEA"

# ── 4. Activar y aplicar ─────────────────────────────────────────────────────
systemctl enable --now nfs-kernel-server 2>/dev/null \
    || systemctl enable --now nfs-server 2>/dev/null \
    || fallo "No se pudo activar el servicio NFS."
exportfs -ra || fallo "exportfs -ra falló (revisa la sintaxis de $EXPORTS_FILE)."

# ── 5. Comprobación ──────────────────────────────────────────────────────────
echo
echo "Exportaciones activas:"
exportfs -v | sed 's/^/    /'
echo
if command -v showmount >/dev/null 2>&1; then
    echo "showmount -e localhost:"
    showmount -e localhost | sed 's/^/    /' || aviso "showmount no pudo consultar (¿rpcbind?)."
fi
echo
ok "IABD-18 exporta $EXPORT_DIR a $RED."
echo "  Desde SMRD-18, para volcar la imagen:  sudo ./GeneraISOsYCabina.sh --iabd18"
echo "  Para comprobarlo desde otro equipo:    showmount -e 10.0.72.138"
