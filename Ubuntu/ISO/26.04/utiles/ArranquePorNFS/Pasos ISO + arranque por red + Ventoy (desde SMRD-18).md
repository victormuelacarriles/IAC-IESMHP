# ISO de instalación + ISO de arranque por red + Ventoy — desde SMRD-18

Receta probada el 2026-12-01 en **SMRD-18** (`10.0.32.138`): ISO IESMHP con modo RDP,
volcada a la cabina **NAS SMRV `10.0.32.253`** y arrancada por red desde una VM.

Todo se ejecuta **como root** (`sudo -i`). Ojo: siendo root, `~` es `/root`, no
`/home/vmuela`. Por eso aquí van **siempre rutas completas**: con `~/Descargas`, el
primer intento buscó la ISO en `/root/Descargas`.

Variables usadas en todos los pasos (pégalas al principio de la sesión):

```bash
REPO=/home/vmuela/CopiaGitHub/IAC-IESMHP
ISO_BASE=/home/vmuela/Descargas/ubuntu-26.04.1-desktop-amd64.iso   # ISO oficial
ISO_IES=/home/vmuela/Descargas/mi-ubuntu.iso                       # ISO IESMHP (paso 1)
NFS=10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP      # cabina SMRV
USBNFS=/home/vmuela/usb-nfs                                        # carpeta del USB de red
ISO_RED=/home/vmuela/Descargas/InstalacionDesdeRed-$(date +%Y%m%d).iso
```

> El nombre de la ISO de red va **sin tilde** (`Instalacion`) para que Ventoy y su
> `ventoy.json` no tengan problemas.

Dependencias (una vez):

```bash
apt install -y xorriso mtools squashfs-tools gdisk dosfstools grub-pc-bin grub-common nfs-common rsync
```

---

## 0. Antes de nada: subir los cambios a GitHub

La ISO **solo embebe** `0b-Github.sh` (y una copia de emergencia de `1b-ModoRDP.sh`,
`comun.sh` y `Autorizados.txt` en `/iac-iesmhp/`). El resto de la cadena
(`1-SetupLiveCD.sh`, `1b-ModoRDP.sh`…) **se clona de GitHub al arrancar**.
→ Haz **commit + push a `main`** antes de probar. Si solo has cambiado scripts que se
clonan, **no hace falta regenerar la ISO**. Solo hay que regenerarla si cambia
`0b-Github.sh`, `0a-CreaISO.sh` o la copia embebida.

## 1. Generar la ISO de instalación (IESMHP)

`0a-CreaISO.sh` usa los ficheros de **la copia local** del repo (la de `$REPO`), así
que esa copia tiene que estar al día.

```bash
cd $REPO/Ubuntu/ISO/26.04
./0a-CreaISO.sh "$ISO_BASE" 0b-Github.sh "$ISO_IES"
ls -lh "$ISO_IES"          # ~6 GB
```

## 2. Volcarla a la cabina (NAS SMRV)

En la cabina va el **contenido** de la ISO (`casper/`, `.disk/`…), **no** el `.iso`.

```bash
mkdir -p /mnt/iso /mnt/nas
mount -o loop,ro "$ISO_IES" /mnt/iso
mount -t nfs -o rw,vers=3 "$NFS" /mnt/nas

# Solo copia si las dos cosas están montadas y la ISO tiene casper/
findmnt /mnt/iso >/dev/null && findmnt /mnt/nas >/dev/null \
  && test -f /mnt/iso/casper/vmlinuz && test -f /mnt/iso/.disk/info \
  && rsync -a --delete --info=progress2 /mnt/iso/ /mnt/nas/ \
  || echo "NO COPIO: revisa los montajes"

cat /mnt/nas/.disk/info                 # debe decir la versión nueva
ls -lh /mnt/nas/casper/ | grep -E "vmlinuz|initrd|live.squashfs"
```

> ⚠️ **No quites la comprobación.** El `rsync` lleva `--delete`. Si `/mnt/iso` está
> vacío porque la ISO no se montó, **vacía la cabina** (pasó el 2026-11-30).

No desmontes `/mnt/iso` todavía: el paso 3 saca de ella el kernel.

## 3. Generar la ISO de arranque por red (USB pequeño, UEFI + BIOS; en BIOS solo modo RDP)

El USB solo lleva cargador UEFI firmado + `vmlinuz` + `initrd`. El resto lo lee por
NFS de la cabina. **Kernel e initrd tienen que salir de la misma ISO que hay en la
cabina**: si no, el kernel no encuentra sus módulos.

### 3a. Preparar la carpeta `$USBNFS`

Sale todo de `$ISO_IES` (no hace falta montar nada):

```bash
mkdir -p "$USBNFS"/{EFI/boot,.disk,boot/grub,live/img1}
xorriso -osirrox on -indev "$ISO_IES" \
  -extract /EFI/boot        "$USBNFS/EFI/boot" \
  -extract /.disk/info      "$USBNFS/.disk/info" \
  -extract /casper/vmlinuz  "$USBNFS/live/img1/vmlinuz" \
  -extract /casper/initrd   "$USBNFS/live/img1/initrd"
chmod -R u+w "$USBNFS"
```

`grub.cfg`: solo hace falta crearlo **la primera vez**. Si ya existe, déjalo.
`set default=2` = **NAS SMRV**, el que arranca solo a los 10 s (headless).
Sin tildes en los `echo`: en BIOS saldrían como `?`.

```bash
cat > "$USBNFS/boot/grub/grub.cfg" <<'EOF'
if [ "$grub_platform" != "efi" ]; then
  echo "Arranque BIOS/Legacy: solo estara disponible el modo RDP."
  echo "Para INSTALAR, active UEFI en la configuracion del equipo."
  sleep 3
fi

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
```

> Las otras cabinas (IABD, Centro) solo arrancan si tienen **la misma imagen** que la
> SMRV, porque el kernel del USB es uno solo. Si no, repite el paso 2 contra ellas.

### 3b. Generar la ISO

```bash
cd "$REPO/Ubuntu/ISO/26.04/utiles/ArranquePorNFS/iso arranque por nfs"
./crea-iso-arranque-nfs.sh "$USBNFS" "$ISO_RED"
ls -lh "$ISO_RED"          # ~120 MB
```

### 3c. Comprobar que todo es coherente (antes de desmontar)

El kernel y el initrd de la ISO de red, los de la ISO IESMHP y los de la cabina
tienen que ser **idénticos**. Así se ve también que la cabina tiene la imagen nueva:

```bash
T=$(mktemp -d)
xorriso -osirrox on -indev "$ISO_RED" -extract /live/img1 "$T/red" 2>/dev/null
md5sum "$T"/red/vmlinuz /mnt/iso/casper/vmlinuz /mnt/nas/casper/vmlinuz
md5sum "$T"/red/initrd  /mnt/iso/casper/initrd  /mnt/nas/casper/initrd
cmp /mnt/iso/casper/minimal.standard.live.squashfs /mnt/nas/casper/minimal.standard.live.squashfs && echo "squashfs live: igual"
rm -rf "$T"
umount /mnt/nas /mnt/iso
```

## 4. Probar en una VM (VMware)

- Firmware **UEFI** y la `$ISO_RED` en el CD.
- Red en **Bridged**, **nunca NAT**. Con NAT, VMware cambia el puerto de origen a uno
  > 1024 y el NAS rechaza el montaje NFS. Casper acaba en la shell `(initramfs)` con
  *«Unable to find a live file system on the network»* (pasó el 2026-12-01 con la VM
  `/home/vmuela/vmware/arrancadered`). Los equipos reales no pasan por NAT.
- ⚠️ **Haz los cambios de la VM (CD, red…) desde la propia ventana de VMware**,
  *VM → Settings*, y **comprueba que la red sigue en Bridged** antes de arrancar.
  Si se edita la `.vmx` a mano con la VM abierta en VMware, al cambiar luego
  cualquier cosa en *Settings* VMware guarda su configuración en memoria y
  **vuelve a poner NAT**. Pasó el 2026-12-01: falló otra vez con el mismo error.
  Para comprobarlo: `grep connectionType /home/vmuela/vmware/arrancadered/arrancadered.vmx`.

Si aun así falla, desde la shell `(initramfs)`:

```sh
cat /run/net-*.conf          # ¿IP por DHCP?
mkdir -p /x && nfsmount -o nolock,ro 10.0.32.253:/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP /x && ls /x/casper
```

## 5. Llevarla en un USB

### 5a. USB dedicado (Rufus / balenaEtcher, desde Windows)

Copia `$ISO_RED` a Windows y grábala con **Rufus en «modo imagen DD»** (no en modo
ISO) o con balenaEtcher. Solo arranca en **UEFI**.

### 5b. Con Ventoy (varias ISOs en el mismo USB)

> ⚠️ **No probado todavía** con estas ISOs. Pruébalo antes en un equipo con monitor.

1. **Instalar Ventoy en el USB** (lo borra entero):
   - Windows: `Ventoy2Disk.exe` → elige el USB → *Opción → Secure Boot Support* activado → *Instalar*.
   - Linux: `sh Ventoy2Disk.sh -i -s /dev/sdX` (`-s` = Secure Boot). Comprueba antes con `lsblk` que `/dev/sdX` es el USB.
2. **Copiar las ISOs** a la partición grande del USB (exFAT, se ve como una
   unidad normal en Windows/Linux). Se copian tal cual, sin «grabar»:
   - `InstalacionDesdeRed-AAAAMMDD.iso` (~120 MB): instalación/RDP **por red** desde la cabina.
   - Opcional: `mi-ubuntu.iso` (~6 GB; exFAT admite más de 4 GB): la misma imagen
     **sin cabina** (necesita igualmente Internet para clonar el repo de GitHub).
3. **Arranque sin nadie delante (headless)**: por defecto Ventoy se queda
   esperando en su menú. Crea `ventoy/ventoy.json` en esa misma partición:
   ```json
   {
     "control": [
       { "VTOY_DEFAULT_IMAGE": "/InstalacionDesdeRed-20261201.iso" },
       { "VTOY_MENU_TIMEOUT": "10" },
       { "VTOY_SECONDARY_TIMEOUT": "5" }
     ]
   }
   ```
   El nombre de `VTOY_DEFAULT_IMAGE` tiene que coincidir **exactamente** con el
   fichero, y se cambia cada vez que se renueva la ISO. `VTOY_SECONDARY_TIMEOUT` es
   para el submenú *normal / grub2 mode* de las versiones nuevas. Comprueba los
   nombres de las opciones en la documentación de tu versión de Ventoy.
4. **Primer arranque con Secure Boot (una vez por equipo, necesita monitor y
   teclado)**: sale *«Verification failed»* → *OK* → *Enroll key from disk* → USB →
   `ENROLL_THIS_KEY_IN_MOKMANAGER.cer` → *Continue* → *Yes* → *Reboot*. A partir de
   ahí arranca solo. Alternativa: desactivar Secure Boot en la BIOS.
5. **Modo de arranque**: elige la ISO → *Boot in normal mode*. Si no aparece el menú
   de GRUB de la ISO de red (con los 4 NAS) o da error, prueba *Boot in grub2 mode*.
   En versiones antiguas de Ventoy se hace con `Ctrl+R` sobre la ISO.

## Al arrancar la imagen (recordatorio)

1. **1ª pregunta** (`0b-Github.sh`, 30 s): **I** o nada → Instalación; **R** → modo RDP.
2. **2ª pregunta** (`1-SetupLiveCD.sh`, 30 s, solo si se eligió Instalación):
   justo antes de borrar los discos, avisa del perfil detectado y de **qué discos
   se van a borrar** (o de que no hay configuración válida) y vuelve a preguntar.
   **I** o nada → instala (o se detiene si no hay configuración válida);
   **R** → modo RDP sin tocar los discos.
3. Modo RDP: Remmina con **una** conexión `10.0.32.X-CAMBIAME!` (destino
   `10.0.32.X`, la X es literal: hay que cambiarla por el octeto del equipo).
