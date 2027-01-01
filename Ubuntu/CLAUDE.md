# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Propósito del proyecto

Automatización del despliegue de Ubuntu 26.04 Desktop en equipos del IES Miguel Herrero (Torrelavega). El flujo genera una ISO personalizada de Ubuntu, que al arrancar particiona los discos, copia el sistema operativo e instala GRUB sin intervención manual.

**Metodología de trabajo**: el usuario arranca la ISO en una máquina virtual (VMware), recoge los logs y los pega aquí para diagnosticar fallos y optimizar el proceso.

### Protocolo de diagnóstico (seguir en este orden)
1. Leer el fichero de cambios más reciente en `Ubuntu/RegistroDeCambios/` para saber qué se tocó en la última sesión y qué consecuencias puede haber tenido.
2. Leer el log pegado o los ficheros de log en `Ubuntu/ISO/26.04/logs/` (ficheros `*.log` y `*.steps`)
3. **Antes de proponer un fix**, cruzar cada `[ERR]` con la lista de falsos positivos conocidos documentada más abajo — muchos errores son del propio script de diagnóstico, no del sistema instalado.
4. Si el error es real (no falso positivo), buscar en el script correspondiente la línea exacta que lo genera y proponer el cambio mínimo necesario.
5. Documentar el fix en `Ubuntu/RegistroDeCambios/YYYYMMDD-Cambios.md` (crear el fichero del día si no existe. Indicar dentro del fichero la hora de los cambios.).

---

## Cadena de ejecución completa

```
0a-CreaISO.sh          ← Se ejecuta en el equipo de desarrollo (Linux), genera la ISO
  └── [ISO bootea]
       └── iac-iesmhp-launch.sh    ← autostart GNOME del Live CD, abre terminal
            └── iac-iesmhp-run.sh  ← instalado en el squashfs por 0a-CreaISO.sh
                 └── 0b-Github.sh  ← PRIMERO pregunta el modo (I/R); luego red, hora, clona el repo
                      ├── [R] 1b-ModoRDP.sh (ISO) → 1d-ModoRDPusuario.sh (ISO, en el terminal) ‖ por detrás: red, clonado, 1e-ModoRDPcapturas.sh (NAS), 1c-ModoRDPresto.sh
                      └── [I] 1-SetupLiveCD.sh     ← particiona discos, monta squashfs capas, prepara chroot
                           └── 2-SetupSOdesdeLiveCD.sh  ← corre DENTRO del chroot, configura el SO instalado
                                └── [reboot → primer arranque]
                                     └── 3-SetupPrimerInicio.service  ← systemd oneshot, configura hostname/IP/Ansible
                                          └── 4-Comprobaciones.sh     ← diagnóstico (llamado desde 2 y 3)
```

---

## Comandos clave

### Generar la ISO (en equipo Linux con Ubuntu)
```bash
# Instalar dependencias
sudo apt install xorriso mtools squashfs-tools gdisk -y

# Actualizar el repo y generar la ISO (antes: commit + push de los cambios)
cd ~/CopiaGitHub/IAC-IESMHP/Ubuntu/ISO/26.04
git pull && chmod +x ./0a-CreaISO.sh
sudo ./0a-CreaISO.sh ~/Descargas/ubuntu-26.04.1-desktop-amd64.iso 0b-Github.sh ~/Descargas/mi-ubuntu.iso
# Argumento 4 opcional: ruta a un PNG personalizado como fondo
# (por defecto imagenesIES/FondoIES-Ubuntu.png)

# ISO completa + volcado a la cabina NFS + ISO pequeña de arranque por red, todo junto:
sudo ISO/26.04/utiles/ArranquePorNFS/GeneraISOsYCabina.sh   # desde ~/CopiaGitHub/IAC-IESMHP/Ubuntu
```
> ⚠ `~/CopiaGitHub/IAC-IESMHP` es la **copia de trabajo** (desde 2026-12-14; antes
> `~/xIAC-IESMHP`). **No** usar aquí `git reset --hard origin/main`: borra lo que
> aún no se haya subido. La ISO toma los scripts de esta carpeta, pero el equipo
> clona de GitHub al arrancar: hay que subir los cambios antes de probarla.

### Ver logs en el equipo instalado
```bash
ls /var/log/IAC-IESMHP/Ubuntu/
# 1-SetupLiveCD.sh.log         ← particionado y copia del FS
# 2-SetupSOdesdeLiveCD.sh.log  ← configuración en chroot
# 2-SetupSOdesdeLiveCD.steps   ← resumen de pasos con timestamps (diagnóstico rápido)
# 3-SetupPrimerInicio.sh.log   ← primer arranque: log ÚNICO de TODO lo que
#                                 lanza el servicio (este script + NombreIP +
#                                 Auto-Ansible + ansible-playbook + 4-Compro-
#                                 baciones). Cada línea con hora; sobrevive a
#                                 cuelgues NVIDIA (sync periódico). Antes había
#                                 además 5-PrimerArranque.log con el MISMO
#                                 contenido — eliminado el 2026-05-18.
# 4-Comprobaciones.sh.log      ← diagnóstico
```

---

## Arquitectura y decisiones clave

### comun.sh — Variables centralizadas (única fuente de verdad)
- **`Ubuntu/ISO/26.04/comun.sh`** centraliza en **un solo sitio** todas las rutas
  y constantes "mágicas" que antes estaban duplicadas a mano en cada script:
  `GITHUB_USER`/`REPO`/`GITREPO`/`GITRAW`, `DISTRO`/`versionDISTRO`,
  `RAIZSCRIPTS` (`/opt/IAC-IESMHP`), `RAIZDISTRO`, `RAIZANSIBLE`, `RAIZLOG`,
  rutas de los sub-scripts (`SCRIPT_LIVECD`…`SCRIPT_AUTOANSIBLE`), ficheros de
  datos (`FICHERO_MACS`, `URL_MACS`, `FICHERO_AUTORIZADOS`) y redes/proxy de aula
  (`RED_IABD`/`RED_SMRD`, `PROXY_IABD`/`PROXY_SMRD`).
- Carga: cada script lo localiza relativo a `${BASH_SOURCE[0]}` y hace `source`.
  En `ISO/26.04/` → `_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"`; en
  `ISO/26.04/utiles/` → `_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"`;
  ambos hacen luego `source "$_DIR/comun.sh"`. No se ejecuta (lleva guarda
  `IAC_COMUN_CARGADO` y no fija `set -e`). **Para mover una ruta, editar solo este fichero.**
- **Excepción `0b-Github.sh`**: corre en el Live CD antes de clonar el repo, así
  que conserva un bloque de arranque con solo `GITHUB_USER`+`REPO` (la única
  duplicación, marcada en el código); tras clonar carga `comun.sh`. Cambiar la
  URL del repo ⇒ tocar `comun.sh` **y** esas dos líneas de `0b-Github.sh`.
- Fichero **nuevo** (2026-06-12): requiere commit+push a `main` antes de generar
  una ISO. Detalle en `Ubuntu/RegistroDeCambios/20260612-Cambios.md`.

### 0a-CreaISO.sh — Generación de la ISO
- **Squashfs multicapa (Ubuntu 26.04+)**: la ISO usa capas `minimal.squashfs` / `minimal.standard.squashfs` / `minimal.standard.live.squashfs`. El script detecta la capa `*.live.squashfs` para insertar el autostart de escritorio, que es donde vive el entorno GNOME.
- **snapd enmascarado**: se enmascaran `snapd.service`, `snapd.socket` y `snapd.seeded.service` vía symlinks a `/dev/null` en el squashfs. Esto reduce el tiempo de arranque del Live CD de ~3 min a ~10 s y bloquea definitivamente `ubuntu-desktop-bootstrap` (el instalador snap de Ubuntu 26.04).
- **Autostart GNOME**: se escribe `iac-iesmhp-setup.desktop` tanto en `/etc/skel/.config/autostart` como en `/home/ubuntu/.config/autostart` para cubrir el caso de que el home del usuario `ubuntu` preexista o se cree desde skel. El `.desktop` llama a `iac-iesmhp-launch.sh`, que aplica el fondo y luego abre un terminal con `iac-iesmhp-run.sh`.
- **ISO híbrida BIOS + UEFI** (v1.7, 2026-12-14; antes solo UEFI): se conserva el GRUB `boot/grub/i386-pc/` de la ISO oficial y se reempaqueta como ella (`--grub2-mbr` con los 432 primeros bytes de la ISO de origen, El Torito BIOS `eltorito.img` + `-eltorito-alt-boot` EFI, MBR protector). Arranca en BIOS y en UEFI, como CD o grabada en USB. Solo se borra `isolinux/` (no se usa). En `grub.cfg` la entrada «UEFI Firmware Settings» va dentro de `if [ "$grub_platform" = "efi" ]`. **La distinción UEFI/BIOS la hace 0b-Github.sh** (en BIOS solo modo RDP). La detección del modo EFI (appended partition GPT vs El Torito) es automática vía `xorriso -report_el_torito`, con fallback a `sfdisk+dd`.

### 0b-Github.sh — Bootstrap en el Live CD
- Se embebe en la raíz del squashfs como `/0b-Github.sh` (no en PATH estándar).
- Enmascara `/usr/sbin/update-initramfs` → `/bin/true` y desactiva `man-db auto-update` antes de cualquier `apt-get install` para evitar bloqueos en el entorno live.
- Espera red con 12 reintentos (5 s cada uno) antes de clonar el repo.
- El repo se clona en `/opt/IAC-IESMHP`.
- **Elección de modo** (v1.1, 2026-11-30; v1.4, 2026-12-01): es **lo primero**
  (el wrapper `iac-iesmhp-run.sh` ya no hace `apt`/git/ssh antes de lanzar 0b,
  `0a-CreaISO.sh` v1.3). Pregunta 30 s por `/dev/tty` y muestra la tecla pulsada:
  - `I` o nada → Instalación: red, hora, git, **`openssh-server` + `ubuntu:ubuntu`
    en el Live** (antes en el wrapper), clonado y `1-SetupLiveCD.sh`.
  - `R` → RDP (v1.6, 2026-12-14): lanza **al instante** la copia de la ISO
    `/iac-iesmhp/1b-ModoRDP.sh` (sin red) y, **en segundo plano**,
    `/iac-iesmhp/1d-ModoRDPusuario.sh` (pregunta el usuario del dominio por
    `/dev/tty` y abre Remmina con su equipo). Desde ahí la salida de 0b va
    **solo a su log** (`exec >>"$LOG0B"`) y sigue por detrás: red, hora,
    clonado y `1c-ModoRDPresto.sh` del repo (`SCRIPT_MODORDP_RESTO`) o, si no
    se pudo clonar, `/iac-iesmhp/1c-ModoRDPresto.sh`. Un `trap EXIT` espera a
    1d antes de salir (si no, el `exec bash` del wrapper competiría por el
    terminal). Con una ISO sin 1d se lanza el del repo tras clonar.
  - Sin terminal o sin nadie delante → el modo por defecto (compatible headless).
  - **Arranque BIOS/Legacy → solo RDP** (v1.9, 2026-12-14): si no existe
    `/sys/firmware/efi`, 0b **no pregunta**: muestra un aviso («la placa ha
    arrancado en modo BIOS… solo está disponible el modo RDP; para instalar,
    activa UEFI») durante 10 s (`ESPERA_AVISO_BIOS`, una tecla lo salta) y sigue
    en RDP aunque la MAC esté en `macs.csv`. La instalación exige UEFI (GPT +
    EFI + grub-efi). `1-SetupLiveCD.sh` (v23.8) lo comprueba también: en BIOS
    no hace la 2ª pregunta ni toca discos y pasa a RDP.
  - **Modo por defecto según `macs.csv`** (v1.8, 2026-12-14; antes v1.5 era por
    IP dinámica en `10.0.33.0/24`): antes de preguntar, 0b mira si la **MAC** de
    alguna tarjeta **física** del equipo (de `/sys/class/net/*/address`, sin `lo`
    ni virtuales, en minúsculas) está en `macs.csv`:
    - **MAC registrada** en `macs.csv` → equipo del proyecto → **por defecto
      Instalación**.
    - **MAC NO registrada** → equipo sin registrar → **por defecto RDP** (cliente
      ligero de examen). RDP es además el defecto si **no se puede comprobar** la
      lista (RDP no toca discos: por seguridad).
    - `macs.csv` se obtiene de **GitHub** (la última versión, `GITRAW` =
      `raw.githubusercontent.com/<user>/<repo>/refs/heads/main/macs.csv`; el repo
      aún no está clonado) y, sin red, de la **copia que 0a mete en la ISO**
      (`/iac-iesmhp/macs.csv`, puede estar desfasada). Espera hasta 10 s a tener
      IPv4 antes de descargar.
    - ⚠ Cambio de comportamiento headless: un equipo **registrado** que arranque
      la ISO **se reinstala solo** (por defecto Instalación); uno **no
      registrado** queda en RDP por defecto. Ya no se usa la red `10.0.33.x`.
- En modo RDP la falta de GitHub o un fallo del clonado no abortan.
- **`git` ya viene en la ISO** (0a-CreaISO.sh v1.6: `apt-get install git` en el
  chroot del squashfs): 0b solo lo instala por red si faltara. El clonado del
  repo no depende de un `apt install` en caliente.
- **Una sola IP al arrancar por red** (0a-CreaISO.sh v1.11, 2026-12-23): el initramfs y
  NetworkManager se identificaban distinto ante el DHCP y cada equipo gastaba dos
  direcciones. El servicio `iac-ip-unica` del Live da a NetworkManager el identificador del
  initramfs antes de que arranque. No actúa si no se arranca por red.
- **Paquetes al día en la ISO** (0a-CreaISO.sh v1.10, 2026-12-23): el Live trae como
  origen de paquetes `file:/cdrom`, que al crear la ISO no existe y hacía fallar
  **entero** el `apt-get update`: la ISO salía sin actualizar y sin git. Ahora se tapa
  durante la actualización (en la imagen queda igual).

### 1b-ModoRDP.sh + 1c-ModoRDPresto.sh + 1d-ModoRDPusuario.sh + 1e-ModoRDPcapturas.sh — Live CD como cliente ligero RDP
- **Orden (2026-12-14)**: al pulsar R, 1b (rápido) y enseguida **1d pregunta el
  usuario** mientras **1c va por detrás** (salida solo a log). El alumno no
  espera a red/clonado/limpieza y, sin nadie delante, la pregunta no retrasa
  el SSH (regla headless 3).
- **Sin otras aplicaciones hasta identificarse** (2026-12-23): 1b crea
  `/run/iac-modordp-bloqueo` (`FICHERO_BLOQUEO_MODORDP`, de root) y activa la
  extensión GNOME `iac-bloqueo@iesmhp.local`, que mientras exista el fichero cierra
  toda ventana que no sea el terminal de la pregunta (también lo ya abierto y otros
  terminales). 1d lo borra al validar. Sin terminal, 1d deja permitido solo Remmina.
  La extensión tiene que venir en la ISO (`0a` v1.9): GNOME Shell no carga las que se
  añaden con la sesión abierta. Si no se activa, 1b lo avisa y sigue sin bloqueo.
- **1b (v2.6) = parte rápida, sin red**: no toca discos. Configura Remmina (teclado español global
  `rdp_keyboard_layout=40A`; **una sola** conexión `10.0.32.X-CAMBIAME!` con
  destino `10.0.32.X` — la X es **literal**, la cambia el alumno — (v1.1),
  ubuntu/ubuntu cifrada con el `secret` del pref, pantalla completa; sin agrupar
  pestañas: `tab_mode=3`, «Tab grouping = None», v2.4); **ya no
  lo lanza** (v2.1: lo abre 1d). Después bloquea al usuario `ubuntu`: contraseña aleatoria
  (solo en `/root/IAC-ModoRDP-password-ubuntu.txt`), fuera de `sudo`, sin
  `NOPASSWD` de casper, regla polkit que niega instalar; claves de
  `Autorizados.txt` en `/root/.ssh/authorized_keys` **y en
  `~ubuntu/.ssh/authorized_keys`** (v2.3, 2026-12-15: como la contraseña de
  `ubuntu` es aleatoria, sin esto no se podría entrar como él por SSH;
  `ssh ubuntu@IP` con clave sirve para diagnosticar su sesión gráfica). Root queda
  sin contraseña válida con `usermod -p '*'`; ⚠ **no usar `passwd -l root`** (v2.6): el
  sshd del Live rechaza la cuenta bloqueada aunque la clave sea correcta.
  **Escritorio sin iconos**
  (v2.2, 2026-12-14): borra todo lo de `~/Desktop` (incluido el icono «Instalar
  Ubuntu») y oculta los iconos automáticos de la extensión DING (`show-home`,
  `show-trash`, `show-network-volumes`, `show-volumes`). Sin bloqueo de pantalla.
- **1c (v1.6) = resto, lento, por detrás**: primero (v1.6) sustituye las claves SSH que 1b tomó de
  la ISO por las de `Autorizados.txt` **de GitHub** (las del clonado o, si falló, descargadas), para
  root y `ubuntu`; sin claves válidas no toca nada. Después instala/arranca `openssh-server`
  (`ssh root@IP` con clave), **espera a que 1d identifique al usuario** (v1.3) y,
  si no es profesor, purga LibreOffice y navegadores. Solo espera mientras 1d
  siga vivo; si 1d termina sin identificar a nadie, **no desinstala nada**
  (excepción: ISO con un 1d anterior a v1.5, que no anota el tipo). **Sin
  `apt-get autoremove`** (v1.2): corre mientras el alumno usa Remmina y, tras
  quitar los metapaquetes del escritorio, podría llevarse Remmina o la sesión.
  **Con un profesor reactiva snapd** (v1.4): la ISO lo trae enmascarado y Firefox, que
  es un snap, no abre sin él. Antes anula `ubuntu-desktop-installer.service` (servicio de
  usuario que espera a snapd y abriría el instalador). Avisa en el terminal al acabar.
  **VMware Tools** (v1.5): si `systemd-detect-virt` dice `vmware`, instala
  `open-vm-tools-desktop` nada más activar SSH, sea profesor o alumno. El proceso de
  usuario (portapapeles) se abre al identificarse: antes lo cierra `iac-bloqueo`.
  Ningún fallo es fatal.
- **1d (v1.6, 2026-12-23) = usuario del dominio → su equipo** (el bind LDAP está
  en el fichero aparte `1d-BindAD.py`, misma carpeta o `/iac-iesmhp/`): pregunta por
  `/dev/tty` el usuario del dominio y la contraseña (con asteriscos) y la valida
  con un **bind LDAP simple** `usuario@iesmhp.local` (Python puro, sin `ldap3`
  ni `ldap-utils`) contra `DCS_AD` (`10.0.1.48`, luego `10.0.1.54`); en cada DC
  prueba LDAPS 636 y después LDAP 389. Va por IP + UPN: **no necesita DNS del
  dominio**. Si falla (credenciales, cuenta bloqueada/caducada según el
  `data XXX` del AD, DC inaccesible) o el usuario no tiene equipo, **vuelve a
  preguntar sin fin**. El equipo sale de `DATOS_USUARIOS` de
  `utilesUbuntuControl/homeAlumno/EnciendeAlumno.py` (`FICHERO_USUARIOS_EQUIPOS`;
  se busca **tras validar al usuario**: la del repo si el clonado de detrás ya
  terminó; si no, se descarga de GitHub; si no hay, avisa y vuelve a
  preguntar). Borra las conexiones de Remmina y crea una
  por equipo asignado (`EQUIPO (usuario)`, RDP ubuntu/ubuntu de
  gnome-remote-desktop; luego se entra en GDM con el usuario del dominio). Con
  un equipo abre directamente esa conexión; con varios (profesores), la lista.
  Sin terminal no pregunta: abre Remmina con la conexión genérica.
  La contraseña no va al log ni a la línea de comandos (stdin de python). Al
  validar, deja usuario+contraseña en `FICHERO_CRED_MODORDP` (`/run`, tmpfs,
  solo root, formato `credentials=` de `mount.cifs`) para que 1e monte el NAS;
  1e lo lee y lo borra. Si luego se identifica otro usuario, 1e cambia a él.
  **Aviso de monitorización** (v1.3, 2026-12-14): antes de abrir Remmina muestra
  un diálogo (zenity; si no, `notify-send`; si tampoco, por el terminal) que
  avisa de que «la sesión va a ser monitorizada por el profesorado del centro.
  Capturas periódicas con acceso permitido al profesor» (texto de la v1.7). Sustituye
  al destello que antes mostraba cada captura (ver 1e).
  **Nombre del equipo** (v1.5): tras validar pasa a `RDP-<usuario>`
  (`hostnamectl` + `/etc/hosts`; lo que no sea letra, número o guion → `-`).
  **Profesores** (v1.5): si la fila del usuario en `DATOS_USUARIOS` es de tipo
  `P`, lo indica en el terminal, no muestra el aviso de monitorización y no deja
  credenciales. 1d escribe `usuario=` y `tipo=` (`P`/`A`) en
  `FICHERO_SESION_MODORDP` (`/run/iac-modordp/sesion`): con `P`, 1c no desinstala
  nada y 1e no captura. Además (v1.6) recupera la administración que quitó 1b,
  **sin contraseña**. Para que nadie más lo aproveche, la contraseña de `ubuntu`
  pasa a ser **la suya del dominio** (solo queda el hash) y la pantalla se bloquea
  a los `BLOQUEO_PANTALLA_PROFESOR` s sin uso (300) — solo con profesores:
  `/etc/sudoers.d/iac-modordp-profesor` (NOPASSWD) y
  `/etc/polkit-1/rules.d/00-iac-00-profesor.rules` (se evalúa antes que la de
  bloqueo de 1b, que no se toca). Si después se identifica un alumno, 1d borra
  los dos, pone otra contraseña aleatoria y quita el bloqueo de pantalla.
- **1e (v1.8, 2026-12-23) = registro de actividad del examen en el NAS** (la
  captura sin destello la hace la **extensión GNOME Shell**
  `iac-captura@iesmhp.local` y la del portal, de respaldo, `1e-CapturaPortal.py`;
  ambas en la misma carpeta o `/iac-iesmhp/`):
  equipos del centro como cliente ligero para una prueba supervisada
  (`PruebaRapidosX3/Actividad`); guarda en el NAS una imagen de la pantalla
  completa cada `CAPTURAS_INTERVALO` s (30) **desde que el alumno se identifica,
  esté o no Remmina conectado** (v1.6; antes solo con una conexión abierta). Aparte
  (v1.7) hace una captura **local** cada `CAPTURAS_LOCAL_INTERVALO` s (5) en
  `DIR_CAPTURAS_LOCAL` (`/var/lib/iac-capturas`, en memoria), donde se conservan todas
  hasta apagar; la subida al NAS va en otro proceso, así que un NAS caído no las frena.
  **No guarda repetidas** (v1.9): si la pantalla no cambia lo apunta en `sin_cambios.txt` (también en el
  NAS), y si solo cambia algo diminuto, como el reloj, guarda una por minuto. Ver `Supervision/CLAUDE.md`.
  Cada captura local lleva su miniatura en `mini/` (v1.8, `1e-ConvierteWebp.py`), para
  el visor del profesor; al NAS no se suben. Lo lanza 0b/1 **tras clonar GitHub y antes de 1c**
  (lo primero del trabajo de fondo), con `setsid`. (1) asegura `cifs-utils`
  (ya en la ISO; si no, lo instala); (2) **captura SIN flash** (v1.3): el API interno
  `org.gnome.Shell.Screenshot` solo atiende a una **lista blanca de emisores**
  (en GNOME 50: `org.gnome.SettingsDaemon.MediaKeys` y el backend del portal,
  ambos ocupados), así que desde fuera del shell da `AccessDenied: Screenshot is
  not allowed` (comprobado en 50.1); reclamar un nombre no sirve. Por eso la
  captura la hace una **extensión de GNOME Shell** (`iac-captura@iesmhp.local`),
  que corre **dentro** del shell —donde `Shell.Screenshot` no tiene esa
  restricción ni destella— y expone el método D-Bus `Capturar(ruta)`. 1e la
  **instala** (en `/usr/share/gnome-shell/extensions/` ya desde el squashfs, o
  en el home del usuario como respaldo) y la **habilita** una vez
  (`gnome-extensions enable`, con `disable-extension-version-validation`; se
  carga en caliente en Wayland), y luego la llama por D-Bus como el usuario del
  Live. Solo si la extensión no está disponible (queda en el log; aviso una vez)
  cae al
  **portal** `org.freedesktop.portal.Screenshot` no interactivo (que sí
  destella), para lo que sigue **preconcediendo el permiso de captura** en el
  almacén de permisos del usuario del Live (tabla `screenshot`); el aviso al
  alumno lo da 1d una sola vez; (3) espera las credenciales de 1d; (4) localiza
  el NAS: la `.NAS_OCTETO` (253) de la red del equipo (`10.0.32.253`,
  `10.0.72.253`…) o, si no responde por SMB 445, `NAS_IP_RESPALDO`
  (`10.0.1.100`); (5) monta `//NAS/PruebaRapidosX3/Actividad/Capturas`
  (`NAS_RUTA_CAPTURAS`) con el usuario del dominio (prueba dominio `IESMHP`,
  luego `iesmhp.local`, luego sin dominio), solo root, y crea la subcarpeta
  `<usuario>`; (6) pasa la captura a **WebP** (`1e-ConvierteWebp.py`, con el
  `python3-pil` que ya trae el Live: guarda la variante que menos ocupe, sin
  pérdida o con calidad 75; si falla, sube el PNG) y la guarda (v1.4) como
  `<usuario>/ModoRdp-<IP2>/<aaaammdd>/ModoRdp-<usuario>-<IP2>-<aaaammdd>-<hhmmss>.webp`.
  `ModoRdp` es fijo (`PREFIJO_CAPTURAS`) e `IP2` son los dos últimos octetos de la
  IP del **terminal de origen** (p. ej. `33.45`), no la del equipo remoto: con
  varias pantallas podría haber varios. Headless: si el
  NAS o el montaje fallan, reintenta cada minuto; nunca pregunta. **El alumno ve en su
  terminal** (v1.5) si se ha montado el NAS, cada captura guardada y los avisos; el log lo
  puede leer sin sudo. Variables en
  `comun.sh` (`NAS_*`, `CAPTURAS_INTERVALO`, `PREFIJO_CAPTURAS`,
  `FICHERO_CRED_MODORDP`, `FICHERO_SESION_MODORDP`). `cifs-utils`
  se incluye en la ISO (`0a-CreaISO.sh` v1.5). **Validado en VM** con la
  ISO del 2026-12-23: la extensión se habilita y captura, sin recurrir al portal
  (con AD y NAS simulados; falta con los del centro).
  - ⛔ **PENDIENTE DE RESOLVER — permisos de la carpeta del NAS** (2026-12-14):
    se quiere que la subcarpeta `<usuario>` solo sea accesible por el propio
    usuario, los administradores y los grupos `IESMHP\grupodepinformatica` y
    `IESMHP\grupoprofesinfo`, y que el alumno **pueda crear capturas pero NO
    borrarlas/modificarlas ni borrar la carpeta** (solo profesorado/admins).
    No implementado todavía. Obstáculo: 1e monta el NAS **con las credenciales
    del propio alumno**, así que en SMB es el dueño de lo que escribe; fijar la
    ACL «crear sí, borrar/modificar no» desde el Live por `setcifsacl` necesita
    los SID de usuario y grupos y el Live no trae herramientas de dominio.
    Opciones barajadas: (A) ACL con herencia en la carpeta padre `Capturas` del
    NAS —robusto, configuración única en el NAS—; (B) montar con una cuenta de
    servicio (proctor) en vez de la del alumno —requiere guardar su contraseña—;
    (C) `setcifsacl` desde el Live —frágil—. Decisión aplazada por el propietario.
- **1f / 1g (1f v1.1, 1g v1.0, 2026-12-23) = supervisión desde el equipo del profesor**, sin NAS.
  Pensada para exámenes en un aula con VLAN propia. Los lanza 1e según quién se
  identifique (y los cambia si después entra otro):
  - **Profesor, `1f-ModoRDPprofesor.sh`**: crea un par de claves SSH de sesión y publica la
    pública en `http://<IP>:922/` (`1f-PublicaClave.py`; solo lectura, sin contraseña). El
    puerto es < 1024 para que un alumno en modo RDP no pueda abrirlo. Cada 10 s
    `1f-RecogeCapturas.py` entra a la vez en todos los alumnos y trae lo nuevo a
    `Escritorio/Capturas/`, con el esquema de la cabina; tiempo límite por equipo, así que
    uno apagado no frena al resto. Mantiene `~/.ssh/iac-alumnos.conf`: `ssh SMRV30` entra
    como root. Con menos de 500 MB libres borra las más antiguas de **su** equipo.
    **Si el equipo del profesor se apaga y vuelve**, basta con identificarse otra vez: los
    alumnos aceptan la clave nueva y se trae todo lo que conservan (lo último primero; unos
    5 min de examen por alumno cada 10 s). Solo falta lo de un alumno que también reiniciara.
  - **Visor, `1f-Visor.html`** (1f v1.1): 1f lo copia como `Escritorio/Capturas/index.html`.
    Mosaico de toda el aula con línea de tiempo, reproducción ×1–×60, «Última captura» y
    vista ampliada de un alumno (← → espacio Inicio Fin Esc). A la izquierda, lista de alumnos
    con casillas para elegir a quién se ve; se oculta con «☰ Alumnos». Hay **una tarjeta por
    usuario y equipo**, «SMRV30 (RDP-SMRV30)»; si el usuario está en varios equipos se añade
    la IP corta, porque todos se llaman igual. Lee `visor/datos.js`, que
    `1f-RecogeCapturas.py` reescribe en cada vuelta; se carga con `<script>` porque desde
    `file://` el navegador no permite `fetch`. Los nombres salen de `EnciendeAlumno.py`.
    La carpeta es autónoma: copiada a otro sitio se abre igual («copia guardada»).
    ⚠ Un navegador **Flatpak** (p. ej. Edge) solo lee algunas carpetas: desde el Escritorio
    recibe únicamente `index.html`, y el visor lo avisa. Descargas y Documentos sí valen.
  - **Icono «Guardar capturas en el NAS», `1f-GuardaCapturas.sh`**: copia toda la carpeta
    a `PruebaRapidosX3/Actividad/Capturas/<profesor>/<aaaammdd-hhmm>/`. Pide cada vez la
    contraseña del dominio (no se guarda; un solo intento por contraseña, para no bloquear
    la cuenta). Mientras copia, la carpeta se llama `….incompleta`. Es **manual**: si el
    profesor apaga sin pulsarlo, las capturas de cada 5 s se pierden.
    ⚠ Contiene las pantallas de toda la clase, y los permisos del NAS siguen sin resolver.
  - **Alumno, `1g-ModoRDPalumno.sh`**: busca la clave en su /24 cada ~10 s
    (`1g-BuscaClave.py`) y la autoriza para root solo desde esa IP (`from=`). El profesor
    sabe qué alumnos hay por quién consulta la clave. Lo ve en su terminal.
  - **Dos claves en la red** (suplantación, o dos profesores a la vez): los alumnos no
    aceptan ninguna y el profesor recibe un aviso con la IP. Con un profesor ya aceptado
    pueden tardar 1 min en verlo.
  - ⚠ Solo funciona dentro de la misma red /24. Riesgo asumido por el propietario: quien
    publique una clave antes que el profesor es aceptado hasta que este arranque.
  - Si en el equipo del profesor se identifica un alumno, se borra la clave y las capturas
    pasan a `/root/Capturas-<fecha>`.
- **Profesor en un Ubuntu instalado** (2026-12-25): `utilesUbuntuControl/Supervision/supervision.sh`
  recoge a los alumnos en modo RDP (entra con su clave de `Autorizados.txt`, sin 1f/1g) y además
  captura a los que están en un Ubuntu instalado. Usa `1f-RecogeCapturas.py` como módulo y el mismo
  visor: al cambiarlos, probar los dos usos. Ver su `CLAUDE.md`.
- Los lanza `0b-Github.sh` (1ª pregunta: 1b y 1d de la ISO; tras clonar, 1e y
  1c del repo) o `1-SetupLiveCD.sh` (2ª pregunta, v23.7: 1b, 1d en segundo
  plano, 1e y 1c con la salida a `/dev/null` —ya tienen su log—, y espera a 1d).
  Orden del trabajo de fondo: **clonar GitHub → 1e (capturas) → 1c (limpieza)**.

### 1-SetupLiveCD.sh — Particionado e instalación del FS (v23.x-zfs)
- **Detección de discos**: ignora USB y loop; usa `lsblk -dno NAME,SIZE,TRAN`.
  Fija una variable explícita `PERFIL` (`CEIABD` | `DISTANCIA`) que se usa en
  todos los bloques que se ramifican según hardware.
  - 2×NVMe → `PERFIL=DISTANCIA` (pequeño=`/` ext4, grande=`rpool` ZFS → `/home`)
  - NVMe+SD → `PERFIL=CEIABD` (NVMe lleva `/` ext4 + `rpool` ZFS; SD lleva `tank` ZFS)
- **2ª pregunta de modo** (v23.4, 2026-12-01): tras detectar los discos y
  **antes de borrar nada**, avisa del perfil y de los discos que se van a borrar
  (o de que no hay configuración válida, guardada en `NO_VALIDO`) y vuelve a
  preguntar 30 s por `/dev/tty`: `I` o nada → sigue (o se detiene con
  `sleep 1000` si no hay configuración válida, como antes); `R` → lanza
  `1b-ModoRDP.sh` (repo, misma carpeta o `/iac-iesmhp/`) sin tocar discos.
  Descarta teclas pulsadas antes de preguntar. Sin terminal → Instalación.
- **Esquema de particiones** (ambos con `sgdisk` y tipos GPT correctos):
  - **DISTANCIA (ZFS en /home desde 2026-09-27, v23.3)**: NVMe pequeño con
    `p1` 1 GiB EF00 (EFI) + `p2` 16 GiB 8200 (swap) + `p3` resto 8300
    (`/` ext4, sin p4); NVMe grande con una única BF00 íntegra (zpool
    `rpool` → `/home`, misma configuración que en CEIABD). Sin `tank` ni `/datos`.
  - **CEIABD (ZFS, v23.0+)**: NVMe pequeño con `sgdisk` y tipos GPT correctos:
    `p1` 1 GiB EF00 (EFI) + `p2` 16 GiB 8200 (swap) + `p3` 100 GiB 8300
    (`/` ext4) + `p4` resto BF00 (zpool `rpool` → `/home`); SDA grande con
    una única BF00 íntegra (zpool `tank` → `/datos`).
- **ZFS en ambos perfiles** (bloque tras montar `/`+`/boot/efi`; `rpool`
  siempre, `tank` solo si hay `ZFS_DATA_PART`, es decir, CEIABD):
  - Instala `zfsutils-linux` en el entorno live (`apt-get install -y`,
    `update-initramfs` ya enmascarado por `0b-Github.sh`).
  - Detecta **Fast Dedup** (OpenZFS ≥ 2.3) y lo activa con
    `-o feature@fast_dedup=enabled` (~50% menos RAM en DDT que dedup
    clásico).
  - Limpia pools previos (`zpool list` + `zpool import -d /dev/disk/by-id`)
    por si la VM se reinstala iterativamente.
  - `zpool create rpool` con `ashift=12, autotrim=on,
    cachefile=/etc/zfs/zpool.cache, compression=zstd, dedup=on,
    recordsize=64K, acltype=posixacl, xattr=sa, atime=off, -R /mnt` sobre
    `/dev/disk/by-id/...-part4` (CEIABD) o `...-part1` del NVMe grande
    (Distancia). Crea `rpool/home` con `canmount=on
    mountpoint=/home` — dataset **único y definitivo** (desde 2026-06-12):
    el rsync vuelca /home al pool y los usuarios viven como directorios
    normales dentro; `2-SetupSOdesdeLiveCD.sh` ya NO lo reestructura.
  - `zpool create tank` análogo pero **sin dedup**, `recordsize=1M`,
    sobre el SDA entero. `zfs create tank/datos` con `mountpoint=/datos`,
    `setuid=off`, `devices=off`; `chmod 1777`.
- **Capas squashfs**: Ubuntu 26.04 combina `minimal.squashfs + minimal.standard.squashfs + minimal.standard.live.squashfs` con overlayfs en `/tmp/merged`; Ubuntu <24.04 usa `filesystem.squashfs` único.
- Copia el FS con `rsync` (excluyendo `/etc/fstab` y `/etc/machine-id`).
- **Post-rsync (ambos perfiles)**: copia `/etc/zfs/zpool.cache` y `/etc/hostid` del
  live a `/mnt/etc/zfs/` y `/mnt/etc/hostid` para que `zfs-import-cache`
  del sistema instalado importe los pools sin escanear discos y sin `-f`.
- Pasa las particiones al chroot mediante `/mnt/tmp/.iac-partitions.env`.
  El formato del fichero incluye `PERFIL=`, `PART_DATA=` (vacío, marcador)
  y, en ambos perfiles, `ZFS_POOL_HOME=rpool`, `ZFS_HOME_DATASET=rpool/home`,
  `ZFS_HOME_PARTID=<by-id>`; solo en CEIABD además `ZFS_POOL_DATA=tank`,
  `ZFS_DATA_DATASET=tank/datos`, `ZFS_DATA_PARTID=<by-id>`.
- **Pre-reboot (ambos perfiles)**: tras `Correcto` del script 2 y antes del
  `reboot`, desmonta bind-mounts virtuales del chroot, `zpool sync` y
  `zpool export` de `tank` (si existe) y `rpool`. Sin esto el sistema instalado vería los
  pools "in use" por el hostid del live. En rama de fallo NO exporta:
  los pools siguen accesibles desde `/mnt` para diagnóstico manual.
- Si `2-SetupSOdesdeLiveCD.sh` termina con la línea literal `Correcto`, reinicia automáticamente; si no, espera 100000 s para diagnóstico.

### 2-SetupSOdesdeLiveCD.sh — Configuración en chroot (v23.12-20261208-singdmnoautologin)
- **cloud-init desactivado** (v23.11): `/etc/cloud/cloud-init.disabled` + `network: {config: disabled}` y se borra `/etc/netplan/50-cloud-init.yaml`. Con cloud-init activo, su `50-cloud-init.yaml` (`dhcp4: true`) se fusiona con el `90-NM-*.yaml` de la IP estática y quedan dos IPs (ver "Bugs corregidos" 2026-10-06).
- **Preámbulo**: carga `.iac-partitions.env` AL INICIO (antes del primer
  `paso`) y deja `PERFIL`, `USA_ZFS` (hay `ZFS_POOL_HOME` → `rpool`, ambos
  perfiles) y `USA_TANK` (hay `ZFS_POOL_DATA` → `tank`, solo CEIABD)
  disponibles globalmente. **Las ramas ZFS dependen de `USA_ZFS`/`USA_TANK`,
  no de `PERFIL`.** Si el fichero no existe (re-ejecución manual desde un
  sistema ya instalado), asume `PERFIL=DISTANCIA` y detecta `rpool`/`tank`
  con `zpool list`.
- **Genera `/etc/fstab`**:
  - **ZFS (`USA_ZFS=1`, ambos perfiles)**: 3 líneas (`/`, `/boot/efi`,
    `swap`). `/home` lo monta `rpool/home` (y `/datos`, `tank/datos` en
    CEIABD) vía `zfs-mount.service`; esas entradas SE OMITEN del fstab. La
    raíz lleva `defaults,noatime`.
  - **ext4 legacy (`USA_ZFS=0`)**: solo para re-ejecuciones sobre equipos
    Distancia instalados antes del 2026-09-27: 4 líneas (`/`, `/boot/efi`,
    `/home` o `/datos` ext4, `swap`).
- **Bloque ZFS (`USA_ZFS=1`, tras "Verificar conectividad")**:
  - Instala `linux-headers-generic` (prerequisito de `zfs-dkms`) y luego
    `zfsutils-linux + zfs-zed + zfs-dkms + zfs-initramfs` con
    `DEBIAN_FRONTEND=noninteractive` y `Dpkg::Options::="--force-confold"`.
  - `systemctl enable zfs.target zfs-import-cache zfs-mount zfs-zed` y
    `systemctl disable zfs-import-scan` (cachefile activo → no hace falta
    escanear discos en cada boot).
  - `zpool set cachefile=/etc/zfs/zpool.cache` para `rpool` y (si existe)
    `tank`, refrescando el cachefile con los binarios del sistema instalado.
- **`/home` = dataset ZFS único** (bloque "Usuarios", ambos perfiles —
  simplificación 2026-06-12, v23.7):
  - `rpool/home` (canmount=on, mountpoint=/home, creado en
    `1-SetupLiveCD.sh`) se usa tal cual. Ya NO se destruye ni se recrea
    como contenedor + dataset por usuario, NO hay cuotas, NO hay re-import
    sin altroot (no se crean datasets nuevos dentro del chroot, que era lo
    que rompía el auto-mount) y NO existe el helper `nuevo-alumno.sh`.
  - Red de seguridad: el script verifica `mountpoint -q /home` y aborta si
    el dataset no está montado (evita escribir al ext4 subyacente).
  - El usuario se crea con `useradd -m` estándar (misma rama que DISTANCIA).
    Alta de usuarios en el equipo instalado: `sudo adduser <usuario>`.
  - Snapshot global `rpool/home@inicial` tras eliminar el usuario `ubuntu`
    del Live CD (para no arrastrar `/home/ubuntu` en el snapshot).
- Genera fstab con UUIDs reales leídos de `blkid` (PART_EFI/SWAP/ROOT del
  `.iac-partitions.env`).
- **Limpia fuentes APT del Live CD (`cdrom:`)**: el rsync arrastra al sistema instalado la entrada `deb cdrom:[Ubuntu ...]/ resolute main` (o el equivalente DEB822 en `/etc/apt/sources.list.d/*.sources`) que el Live CD añade automáticamente. Sin limpiarla, `apt update` falla con "El repositorio file:/cdrom ... no tiene un fichero de Publicación". El paso depura `sources.list` y `*.list` con `sed`, y elimina los `.sources` (DEB822) cuyo `URIs:` apunte a `cdrom:`.
- **Fondo de escritorio** (dos capas): GSettings schema override (`99-iac-iesmhp-wallpaper.gschema.override`) como valor predeterminado compilado, más `dconf system-db:local` como override en runtime. Si `dconf update` falla en chroot, la capa GSettings garantiza el fondo igualmente.
- **Plymouth logos**: copia `bgrt-fallback.png` y `watermark.png` desde `imagenesIES/` a los temas spinner/bgrt **antes** de `update-initramfs`, para que la imagen instalada use los logos del IES.
- **Elimina autostart del Live CD**: borra `iac-iesmhp-setup.desktop` de `/etc/skel/.config/autostart` y `/home/ubuntu/.config/autostart` para que GNOME no lo ejecute en cada login del sistema instalado.
- **GDM — sin inicio automático** (simplificado el 2026-12-08, v23.12):
  1. `AccountsService/users/ubuntu` eliminado + `usuario` registrado.
  2. `/etc/gdm3/custom.conf.d` eliminado + `custom.conf` sobrescrito **una sola vez, al instalar** con `AutomaticLoginEnable=false`, `TimedLoginEnable=false`, `InitialSetupEnable=false`, `WaylandEnable=true`. Es la **única** escritura de `custom.conf` en toda la cadena.
  3. `casper.service` enmascarado vía symlink a `/dev/null` (inofensivo; se conserva).
  - **Eliminados** (2026-12-08): `iac-gdm-noautologin.service` (reescribía `custom.conf` en **cada** arranque), la re-escritura post-upgrade de `3-SetupPrimerInicio.sh` y el `debconf-set-selections gdm3/daemon_section/*` (claves que no existen). Se basaban en hipótesis que no se cumplen: el postinst de gdm3 no toca `custom.conf`, es un conffile y siempre se usa `--force-confold`, y casper solo actúa en el Live CD. El servicio pisaba cualquier cambio legítimo (inicio automático, `[debug]`...). Los síntomas de mayo ("escritorio sin login", "GDM Greeter") eran casi seguro el bug del greeter de 2026-05-14 (`session-name`), no un inicio automático. Los equipos antiguos los limpia el rol Ansible `basicos`.
  - **No vuelvas a añadir** un servicio que reescriba `custom.conf` en cada arranque. Si hace falta el inicio automático en un equipo (p. ej. VM W11 de IABD-03/16), se pone `AutomaticLoginEnable=true` + `AutomaticLogin=<usuario>` en `custom.conf` (mejor desde un rol Ansible). ⏸️ **Aparcado** por decisión del propietario (2026-12-08): ese rol no se hace por ahora. IABD-03/16 siguen con el `w11-autologin.service` manual, que no está en el repo.
- **GDM — greeter usa formulario de login, no escritorio**: Ubuntu 26.04 lanza el greeter como el usuario `gdm-greeter` con `gnome-session` sin `--session=`, lo que cae al default `'ubuntu'` y arranca el escritorio en vez del login. Tres capas para forzar `gnome-login.session`: (a) AccountsService `/var/lib/AccountsService/users/gdm-greeter` con `Session=gnome-login` + `XSession=gnome-login` + `SystemAccount=true`; (b) dconf system-db `gdm` con `session-name='gnome-login'` y lock en `/etc/dconf/db/gdm.d/locks/00-session-name`; (c) perfil `/etc/dconf/profile/gdm-greeter` apuntando a `system-db:gdm` para que el nuevo usuario lea el system-db.
- **gnome-initial-setup**: marcadores creados en rutas antiguas (`~/.config/`) y nuevas (`~/.local/share/`, Ubuntu 26.04+) para `gdm3`, `skel` y `usuario`. Evita que GDM lance el asistente de bienvenida como sesión propia ("GDM Greeter"). **Además (2026-10-05, v23.9)** se enmascaran a nivel de sistema, para todos los usuarios (locales y de dominio), las unidades de usuario `gnome-initial-setup-upgrade-login.service` y `gnome-initial-setup-first-login.service` con enlaces a `/dev/null` en `/etc/systemd/user/` (equivale a `systemctl mask`; no se usa `--global mask`). Motivo: en 26.04 `gnome-initial-setup --upgrade-user` salta tras el primer inicio (hay `gnome-initial-setup-done` pero no `gnome-initial-setup/upgrade-26.04-done`) y genera un bucle de diálogos de polkit cada minuto (`com.ubuntu.whoopsiepreferences.change`). Revertir: borrar los dos enlaces. Equipos instalados antes: `sudo utiles/DesactivaInitialSetup.sh` (`--revertir` para deshacer). Comprobar: `systemctl --user is-enabled gnome-initial-setup-upgrade-login.service` → `masked`.
- **Contraseñas via Python inline**: genera hash SHA-512 con `openssl passwd -6` y lo escribe directamente en `/etc/shadow` via regex, sin pasar por PAM (`pam_pwquality` rechaza contraseñas cortas como 'root'/'usuario'). `useradd` se ejecuta **antes** de este bloque para que el usuario exista en shadow. Si el hash no queda escrito, sale con `sys.exit(1)`.
- **Check `/etc/nologin`**: si existe, bloquea todos los logins normales. El script lo detecta y elimina.
- **VMware — Wayland software rendering**: tras instalar el servicio GDM, detecta VMware con `systemd-detect-virt`. Si es VMware, escribe `LIBGL_ALWAYS_SOFTWARE=1` en `/etc/environment` para que Mesa llvmpipe permita iniciar sesiones Wayland sin aceleración 3D. En máquinas físicas, `systemd-detect-virt` devuelve "none" y este bloque no se ejecuta.
- **Timeout y menú GRUB**: `GRUB_TIMEOUT=5` y `GRUB_TIMEOUT_STYLE=menu` se fijan en `/etc/default/grub` para que el menú sea visible 5 s antes de arrancar la entrada por defecto.
- **Segunda entrada GRUB (modo texto)**: se crea `/etc/grub.d/11_iac_texto`, un script ejecutable que `update-grub` invoca en cada regeneración. Genera una entrada `'Ubuntu - Sin entorno grafico (modo texto)'` con `systemd.unit=multi-user.target`, que arranca en consola sin GDM/GNOME. El script lee el kernel, el initrd y el UUID de root dinámicamente (`/boot/vmlinuz-*`, `/boot/initrd.img-*`, `/etc/fstab`), por lo que sobrevive a actualizaciones de kernel.
- **Parche grub.cfg**: `update-grub` en chroot a veces escribe `root=/dev/nvme0n1p3` en lugar de `root=UUID=...`. El script lo detecta y parchea con `sed`.
- **Casper hooks**: se eliminan directamente con `rm -rf` (sin `apt remove`) para evitar que los triggers dpkg se bloqueen en el chroot. Hooks afectados: `/usr/share/initramfs-tools/hooks/casper` y variantes.
- `update-initramfs -c -k all` (create, no update) tarda 2–4 min; es el paso más lento. Se usa `-c` porque en sistemas instalados desde squashfs no existe initramfs previo y `-u` no crearía uno nuevo.
- **Re-ejecución de `update-grub` tras initramfs**: si grub.cfg no tiene línea `initrd` (generado cuando initrd.img aún no existía), se re-ejecuta `update-grub` y se re-aplica el parche UUID.
- Crea el servicio systemd `3-SetupPrimerInicio.service` con `WantedBy=multi-user.target` y solo `After=network-online.target` (**sin** `graphical.target` desde v23.10: sin monitor el servicio no arrancaba). Instala además `openssh-server` en el chroot (tras ZFS) para tener SSH desde el primer arranque.
- Termina siempre con `echo "Correcto"` si todo fue bien (1-SetupLiveCD lo comprueba con `tail -n1`).

### 3-SetupPrimerInicio.sh — Primer arranque
- Detecta el aula por el tercer octeto de la IP: 72→IABD, 32→SMRV.
- Configura proxy apt según aula: `10.0.72.140:3128` (IABD) o `10.0.32.119:3128` (SMRV).
- `apt-get install` y `apt-get full-upgrade` usan `-o Dpkg::Options::="--force-confold"`: se conservan los conffiles modificados (p. ej. `custom.conf` de GDM). El antiguo bloque `dpkg --configure -a` con `debconf-set-selections` de gdm3 está comentado.
- **Ya no** reescribe `/etc/gdm3/custom.conf` tras el upgrade (quitado el 2026-12-08, v22.26; ver "GDM — sin inicio automático").
- En VMware: instala `open-vm-tools-desktop` y confirma/añade `LIBGL_ALWAYS_SOFTWARE=1` en `/etc/environment`.
- Instala `ssh` y `ansible`, habilita `PermitRootLogin yes` y hace `apt-get full-upgrade`.
- Muestra progreso al usuario mediante diálogos `zenity` en todas las sesiones gráficas activas.
- Se autodeshabilita con triple mecanismo: `systemctl disable` + `rm` del `.service` + `mv "$0" "$0.borrado"`.
- Ejecuta `NombreIP.sh` (resuelve MAC→hostname y opcionalmente convierte DHCP a IP estática).
- Ejecuta `Auto-Ansible.sh` y lanza directamente `ansible-playbook roles.yaml` desde `$RAIZANSIBLE`.

### Configuración Ansible (post-instalación)
La fase Ansible (software, NFS de aula, drivers, claves SSH…) está **documentada con sus propios CLAUDE.md** dentro de `Ubuntu/ansible/`:
- `Ubuntu/ansible/CLAUDE.md` — describe `roles.yaml` (playbook maestro), inventarios `*.ini`, comandos de ejecución, estado de cada rol (activo/comentado/legacy) y convenciones (caché apt, detección de aula por IP, equipo `-00` = servidor NFS).
- `Ubuntu/ansible/roles/<rol>/CLAUDE.md` — un fichero por rol (`basicos`, `horaHTTP` (sincroniza la hora en cada arranque por NTP y, si está filtrado el UDP 123, por HTTP; service+timer), `clienteNAS`, `certificados`, `comparteaula` + legacy `comparteaula32`/`comparteaula72`, `DirtyFrag`, `flatpak`, `DesinstalaLibreOffice` (purga el LibreOffice nativo para usar el Flatpak; comentado en `roles.yaml`), `nvidia`, `obs` (OBS como `.deb`; comentado en `roles.yaml`, se usa el Flatpak; playbook propio `obs.yaml`), `vscode`, `AWScli` (AWS CLI v2 de sistema; instala o actualiza a la última, timer semanal), `Terraform` (Terraform de HashiCorp de sistema; instala o actualiza a la última, timer semanal), `rdp` (servidor RDP nativo de GNOME; sustituye al antiguo `xrdp`), `vmware`, `Docker` (instalación de sistema para uso rootless; sustituye al antiguo `contenedores`), `preparaAD` (prerequisitos de unión a dominio Active Directory; no une por defecto)) con tareas, variables e issues conocidos.
- `Ubuntu/ansible/rolesUsuario/CLAUDE.md` — configuraciones por usuario (`~/.ssh`, dotfiles…), ejecutadas **como el usuario** (no root). Carpeta nueva, en construcción; aún no enganchada a `roles.yaml`.
- **Al diagnosticar/modificar la fase Ansible, leer primero esos CLAUDE.md** (sobre todo el de `Ubuntu/ansible/` para saber qué roles están activos en `roles.yaml`).
- **⛔ Requisito VMware**: VMware Workstation debe quedar instalado y **nunca** pedir «Kernel Module Updater» ni contraseña para compilar. El primer arranque instala un kernel nuevo (`full-upgrade`) y Ansible corre sin reiniciar, así que el rol `vmware` (el **último** de `roles.yaml`) compila vmmon/vmnet para **todos** los kernels y deja hooks en `/etc/kernel/{postinst.d,header_postinst.d}` + `iac-vmware-modulos.service`. Cualquier cambio en el orden de `roles.yaml`, el upgrade del script 3 o el kernel debe respetarlo. Detalle en `Ubuntu/ansible/roles/vmware/CLAUDE.md`.

### 4-Comprobaciones.sh — Diagnóstico (v1.6-20261006-red)
Comprueba en 9 secciones: (1) kernel+initramfs+NVMe+casper, (2) grub.cfg con UUIDs+línea initrd, (3) fstab vs blkid, (4) lsblk particiones, (5) paquetes clave (casper por ficheros en disco, no dpkg; ubiquity; dpkg --audit), (6) initramfs-tools config (MODULES=most, RESUME=none), (7) GRUB EFI instalado (grubx64.efi, módulos), (8) servicios systemd fallidos + SSH (solo si sistema arrancado, no en chroot), **(8b) red: cloud-init desactivado, sin `/etc/netplan/50-cloud-init.yaml` y (arrancado) una sola IPv4 por interfaz ethernet**, **(9) ZFS — solo si hay zpool importado: salud de pools, datasets esperados (`rpool/home` montado en `/home`; `tank/datos` en `/datos` solo si existe el pool `tank`), propiedades dedup/compresión/fast_dedup, servicios systemd zfs-*, módulo zfs.ko en initramfs**. Genera resumen ERRORES/AVISOS al final. **Cuando ERRORES=0, reinicia automáticamente tras cuenta atrás de 30 s.** Útil como primer análisis al pegar un log.

**Falsos positivos conocidos en 4-Comprobaciones.sh** — verificar antes de asumir que el sistema está roto:

| Mensaje `[ERR]` en el log | Causa real | ¿Es un problema real? |
|---|---|---|
| `casper está instalado` (sección 5, pre-2026-04-30) | dpkg lo marca como instalado pero los hooks ya fueron borrados con `rm -rf` en el chroot | No — los hooks no están en disco; el initramfs se generó limpio |
| `UUID 68 (/boot/efi) → ningún dispositivo` (sección 3, pre-2026-04-30) | Regex `[a-f0-9-]+` trunca UUIDs FAT con mayúsculas (`68AA-2FED` → `68`) | No — la partición EFI existe; era un bug del regex |

**Diagnóstico rápido de la sección 3 (FSTAB)**: si hay un `[ERR]` de UUID para `/boot/efi` pero `lsblk` (sección 4) muestra esa partición con un UUID del tipo `XXXX-YYYY` (4+4 hex en mayúsculas, formato FAT), es falso positivo — el UUID FAT usa mayúsculas y el regex debe ser `[a-fA-F0-9-]+`.

**Diagnóstico rápido de la sección 5 (casper)**: si la sección 1 dice `[OK] Hooks casper: no presentes` pero la sección 5 dice `[ERR] casper está instalado`, es falso positivo — dpkg tiene el registro pero los hooks no existen en disco y no afectan al initramfs.

---

## Configuraciones de hardware soportadas

| Aula      | Disco pequeño       | Disco grande      |
|-----------|---------------------|-------------------|
| Distancia | NVMe 0.5 TB (EFI 1G, swap 16G, `/` ext4 resto) | NVMe 2.0 TB (ZFS → `rpool` → `/home`) |
| CEIABD    | NVMe 0.5 TB (EFI 1G, swap 16G, `/` 100G ext4, p4 ZFS → `rpool`) | SDA 1.0 TB (ZFS → `tank` → `/datos`) |

**Ambos perfiles** llevan ZFS en `/home` (zpool `rpool` con dedup + zstd,
misma configuración). **Solo CEIABD** lleva además `/datos` (zpool `tank` con
zstd). Distancia pasó de ext4 a ZFS el 2026-09-27; los equipos instalados antes
siguen con `/home` ext4. Dedup en 2 TB consume bastante RAM (DDT); asumido
conscientemente (equipos de 64 GB). Detalle operativo en "ZFS — operación".

---

## ZFS — operación (CEIABD y Distancia; `tank` solo CEIABD)

### Pools y datasets

```
rpool                         (ashift=12, autotrim=on, compression=zstd, dedup=on,
                               recordsize=64K, feature@fast_dedup=enabled si ≥ 2.3)
└── rpool/home                (canmount=on, mountpoint=/home — dataset ÚNICO, SIN cuotas;
                               todos los usuarios son directorios normales dentro)

tank  [solo CEIABD]           (ashift=12, autotrim=on, compression=zstd, recordsize=1M)
└── tank/datos                (canmount=on, mountpoint=/datos, setuid=off,
                               devices=off, permisos 1777)
```

> **Simplificación 2026-06-12**: antes `rpool/home` era un contenedor
> `canmount=off` con un dataset hijo por usuario (`rpool/home/usuario`,
> `rpool/home/<alumno>` vía helper `nuevo-alumno.sh`). Todo eso se eliminó:
> un solo dataset, sin cuotas, sin helper. Los equipos instalados antes de
> esa fecha conservan la estructura antigua.

- `/etc/zfs/zpool.cache` se copia desde el live al sistema instalado para que
  `zfs-import-cache.service` importe los pools sin escanear discos al boot.
- `/etc/hostid` se copia también para que `zfs-import-cache` no necesite `-f`
  (los labels ZFS guardan el hostid del creador).
- `/etc/fstab` NO contiene entradas para `/home` ni `/datos`: las monta
  `zfs-mount.service`.

### Alta de un usuario nuevo

```bash
sudo adduser <usuario>
# Privilegios opcionales a posteriori:
sudo usermod -aG sudo <usuario>      # administrador
sudo usermod -aG docker <usuario>    # uso de Docker
```

Flujo estándar de Linux: el home es un directorio normal dentro del dataset
`rpool/home` (hereda compresión y dedup del pool automáticamente). No hay
datasets por usuario ni cuotas. El antiguo helper
`/usr/local/sbin/nuevo-alumno.sh` fue eliminado el 2026-06-12 (puede seguir
presente en equipos instalados antes de esa fecha — no usarlo).

### Operaciones habituales

```bash
# Estado y espacio
zpool status            # salud de vdevs
zpool list              # tamaño, dedupratio, capacidad
zfs list                # datasets, used, avail, mountpoint
zfs list -t snapshot    # snapshots existentes

# Ratio de deduplicación (clave para decidir si compensa)
zpool get dedupratio rpool

# Rollback al snapshot @inicial — OJO: afecta a TODO /home (todos los usuarios)
zfs rollback rpool/home@inicial

# Snapshot manual de todo /home (cron sugerido)
zfs snapshot rpool/home@$(date +%Y%m%d)

# Borrar snapshots antiguos (conserva @inicial)
zfs list -H -o name -t snapshot rpool/home | grep -v '@inicial' | xargs -r -n1 zfs destroy

# Cuotas: NO se usan (dataset único sin cuota). Si algún día hiciera falta
# limitar por usuario sin datasets, ZFS soporta cuotas de usuario POSIX:
zfs userspace rpool/home                  # consumo por usuario
zfs set userquota@<u>=200G rpool/home     # cuota por usuario (opcional)
zfs set userquota@<u>=none rpool/home     # quitarla

# Backup vía zfs send (incremental, requiere snapshot común)
zfs snapshot rpool/home@backup-20260601
zfs send -i @inicial rpool/home@backup-20260601 | ssh backup-host "zfs recv tank-backup/home"

# Scrub manual (programado por zfs-zed mensualmente por defecto)
zpool scrub rpool
zpool scrub tank
```

### Diagnóstico

`4-Comprobaciones.sh` sección 9 cubre: salud de pools, datasets esperados
(`rpool/home` montado en `/home`, `tank/datos` montado en `/datos`),
propiedades (`compression`, `dedup`, `recordsize`, `dedupratio`, feature
`fast_dedup`), servicios systemd (`zfs-import-cache`, `zfs-mount`,
`zfs-zed`) y módulo `zfs.ko` en initramfs.

---

## Reinstalación por red — `ISO/26.04/utiles/ArranquePorNFS/`

Herramientas **manuales del operador**, fuera de la cadena automática, para
arrancar el Live de instalación desde un **export NFS** del NAS
(`10.0.72.253` / `10.0.32.253` / `10.0.1.100` en
`/mnt/DiscosRapidos/LiveCDs/Ubuntu26.04-IESMHP`), que contiene el **contenido
extraído** de la ISO (`casper/`), no el `.iso`. Parámetros de arranque:
`boot=casper netboot=nfs nfsroot=<servidor:/ruta> ip=dhcp`.

- **`grub-nfs-live.sh servidor:/ruta`** (opción A, equipo con Linux + SSH):
  comprueba el NFS, pide confirmación (`read -p`, excepción permitida en la
  regla 4 del `CLAUDE.md` raíz), copia `vmlinuz`/`initrd` a `/boot/live`, hace
  copia de `/etc/default/grub` + `/etc/grub.d` en `/root/grub-backup-*.tar.gz`,
  **desactiva todas las demás entradas de GRUB** y crea `/etc/grub.d/09_nfs_live`
  como entrada por defecto (timeout 5 s). `--restaurar <copia>` lo deshace.
- **Receta completa desde SMRD-18** (ISO + cabina + ISO de red + VM + Ventoy):
  `Pasos ISO + arranque por red + Ventoy (desde SMRD-18).md`. VM de prueba en
  **Bridged** (con NAT el NAS rechaza el NFS).
- **`iso arranque por nfs/crea-iso-arranque-nfs.sh`** + `Pasos para generar una
  iso autorrancable.md` (opción B): USB/ISO híbrida pequeña con un menú de
  servidores NFS. Arranca en UEFI (shim y GRUB firmados de la ISO oficial) y,
  desde 2026-12-14, también en BIOS/Legacy (GRUB i386-pc completo); en BIOS el
  `grub.cfg` solo avisa y el Live ofrece **solo el modo RDP** (antes se apagaba).
- Kernel/initrd locales **deben coincidir** con el squashfs del NAS: si se
  actualiza la imagen, hay que volver a copiarlos.
- Ojo sin monitor: la instalación del Live IESMHP la lanza un autostart de GNOME,
  y en la opción A un fallo del NFS deja el equipo en la shell de initramfs sin SSH.

Detalle completo, observaciones y riesgos: `ISO/26.04/utiles/ArranquePorNFS/CLAUDE.md`.

---

## Ficheros de datos

- `macs.csv` — en raíz del repo (`/opt/IAC-IESMHP/macs.csv`). Formato: `MAC, Equipo, IPf, Comentario` (las líneas que empiezan por `#` son comentarios). Por la MAC se asigna el nombre del equipo (`prefijo-NN`, `-00` reservado al profesor) y, si la interfaz está en DHCP, se convierte a IP estática conservando máscara/gateway/DNS y cambiando solo el último octeto por `IPf`. Usado por `2-SetupSOdesdeLiveCD.sh` y `NombreIP.sh`.
- `Autorizados.txt` — claves SSH públicas autorizadas para `root` y `usuario`.
- `FondoIES-Ubuntu-Gris.png` — fondo de escritorio embebido en el squashfs. Vive en `Ubuntu/ISO/26.04/imagenesIES/` (junto a los demás fondos y los logos Plymouth `bgrt-fallback.png`/`watermark.png`), **no** en la raíz del repo.

---

## Registro de cambios

Los cambios realizados en cada sesión de trabajo se documentan en:
```
Ubuntu/RegistroDeCambios/YYYYMMDD-Cambios.md
```
Antes de modificar un script, consulta ese directorio para evitar repetir correcciones ya aplicadas que funcionaron mal. Los nuevos cambios regístralos allí indicando también la hora y minuto en que los realizastes. 

---

## Issues conocidos y áreas en optimización

- **`0b-Github.sh` línea 54**: comentario `#####FALLA AQUí!` — en alguna versión se bloqueaba antes del `apt-get install git`. Mitigado enmascarando `update-initramfs` (tanto `/usr/local/sbin/` como `/usr/sbin/`) y `man-db` antes de cualquier apt.
- **`Auto-Ansible.sh` línea 38**: `ssh-keygen -F $HOSTNAME` falla. Pendiente de corrección.
- **snapd en Live CD**: si en futuras ISOs snapd vuelve a arrancar, los síntomas son arranque lento (~3 min) y bloqueo de `ubuntu-desktop-bootstrap` antes del autostart.
- **Wayland en VMware sin 3D**: si la sesión Wayland sigue fallando en la VM (GDM vuelve al login sin mensaje de error), verificar **Habilitar aceleración 3D** en Display → Accelerate 3D graphics de VMware. Con eso y `open-vm-tools-desktop`, Wayland funciona sin necesidad de `LIBGL_ALWAYS_SOFTWARE`.
- **Hora en VMware**: en una máquina virtual VMware, activar **Settings → Options → VMware Tools → "Synchronize guest time with host"**. El UDP 123 (NTP) suele estar filtrado en las aulas y en VMware con host Windows el RTC se reinterpreta en cada arranque, así que el reloj del guest deriva entre reinicios. Con esta opción el host mantiene la hora correcta (complementa al rol `horaHTTP`; imprescindible si el equipo se une a un dominio AD, donde Kerberos exige <5 min de desfase con el DC).

### Bugs corregidos (historial para no repetirlos)

- **2026-10-06 — VMware pide compilar módulos («Kernel Module Updater» + sudo) al abrirlo por primera vez**: el `full-upgrade` de `3-SetupPrimerInicio.sh` instala un kernel nuevo; Ansible corre sin reiniciar y el rol `vmware` solo compilaba vmmon/vmnet para `ansible_kernel` (el viejo). Tras el reinicio, con el kernel nuevo, faltaban los módulos. **Fix**: el rol compila para todos los kernels instalados con `iac-vmware-modulos.sh` (`make VM_UNAME=<k>`, sin GUI); añade hooks de kernel y `iac-vmware-modulos.service` en cada arranque; pasa a ser el último de `roles.yaml`. Pista: `for k in $(ls /lib/modules); do modinfo -k $k vmmon; done`.

- **2026-10-06 — Equipo físico con DOS IPv4 (la estática de `macs.csv` + otra `secondary dynamic` de DHCP)**: cloud-init (viene en 26.04 Desktop) escribe en el primer arranque `/etc/netplan/50-cloud-init.yaml` con `dhcp4: true`. Cuando `NombreIP.sh` pasa a manual, NM guarda `90-NM-<uuid>.yaml` **sin** `dhcp4`, y netplan fusiona los dos: perfil `auto` + `ipv4.addresses` ⇒ NM pone las dos IPs. En la VM (NAT) no aparece porque allí no se pasa a estática. **Fix**: `2-SetupSOdesdeLiveCD.sh` v23.11 desactiva cloud-init y borra el 50. `NombreIP.sh`: un solo `nmcli modify`, `quitar_dhcp_cloudinit`, conexión activa, espera de IP, la rama dinámica vacía `addresses`, comprobación final. `4-Comprobaciones.sh` sección 8b. Equipos ya instalados: `sudo bash utiles/QuitaDHCPcloudinit.sh` (conectando por SSH a la IP estática). **Regla**: en netplan nunca dejes dos YAML para la misma interfaz; omitir una clave no la anula, la hereda del otro fichero.

- **2026-10-05 — Sin monitor, tras el primer reinicio SSH da "Connection refused" y la instalación no sigue**: `3-SetupPrimerInicio.service` tenía `After=graphical.target`; sin monitor GDM/Wayland no completa `graphical.target` y el servicio no arranca (al conectar el monitor, sigue solo). Además formaba un ciclo de ordenación con `WantedBy=multi-user.target`. SSH solo se instalaba en el script 3 → nada escuchando en el 22. **Fix** (v23.10): unidad solo `After=network-online.target`; `openssh-server` instalado y `ssh.socket` habilitado ya en el chroot del script 2.
- **2026-09-25 — `1-SetupLiveCD.sh` parado tras `apt-get install zfsutils-linux` (CEIABD)**: el log acaba en `Procesando disparadores para libc-bin` y no avanza. `ps` muestra `apt-get` en estado **`T`** (detenido por señal de control de terminal, no colgado): con stdin = terminal y stdout = pipe a `tee` (`exec > >(tee ...)`), apt se para al volver a tocar el tty tras dpkg. Apareció cuando apt empezó a *actualizar* zfsutils-linux (5 → 5.1). Desbloqueo en caliente: `kill -CONT <pid>`. **Fix**: `</dev/null` en los `apt-get` del bloque ZFS **y** en la llamada `chroot /mnt "$SCRIPT2" </dev/null | tee ...` (el script 2 heredaba el terminal y se paraba igual en su PASO 9). Blindaje de toda la cadena: `exec </dev/null` en `1-SetupLiveCD.sh` (tras `loadkeys`) y en `3-SetupPrimerInicio.sh`; `</dev/null` en los apt-get de `0b-Github.sh` y al lanzar `0b-Github.sh` desde `iac-iesmhp-run.sh` (`0a-CreaISO.sh`). **Regla**: cualquier script que haga `exec > >(tee ...)` y luego `apt-get` debe tener stdin en `/dev/null`. Pista para casos futuros: si un script "se cuelga" en apt, mirar el `STAT` en `ps` antes de nada.

- **2026-05-20 — `/home/usuario` queda root:root sin skel tras instalar (CEIABD)**: el pool `rpool` se importa en `1-SetupLiveCD.sh` con `zpool create -R /mnt` (altroot) para que los datasets se monten bajo `/mnt/*` durante el rsync. Esa `altroot` PERSISTE en el pool (es runtime-only, solo se puede cambiar via export+import). Dentro del chroot, cuando `2-SetupSOdesdeLiveCD.sh` hace `zfs create -o canmount=on rpool/home/usuario`, el auto-mount calcula `path = altroot + mountpoint = /mnt + /home/usuario = /mnt/home/usuario` y se lo pasa al syscall `mount`; el kernel resuelve esa ruta relativa al root del proceso (chroot root = host:`/mnt`) → host:`/mnt/mnt/home/usuario`, fuera del árbol → mount falla silenciosamente (no afecta al exit code de `zfs create`). `useradd -m`, `cp -aT /etc/skel` y `chown -R` siguientes caen al **ext4 subyacente**, el snapshot `@inicial` se toma del dataset ZFS vacío y, al rebotar, `zfs-mount.service` monta el dataset encima ocultando el contenido bueno. Síntoma: GDM «Sin Carpeta Personal», `mkdir` denegado en `/home/usuario`, dataset con `used` mínimo y solo `verLog.sh` (que escribe `3-SetupPrimerInicio.sh`). Pista: `zfs list` dentro del chroot muestra los mountpoints con prefijo `/mnt/` (delata la altroot residual). **Fix**: en `2-SetupSOdesdeLiveCD.sh` PASO 11, entre destruir `rpool/home` y recrearlo, `zpool export rpool && zpool import -d /dev/disk/by-id rpool` (sin `-R`) + `zpool set cachefile=`. Tras esto altroot=`-` y el auto-mount funciona. Además: red de seguridad `mountpoint -q /home/usuario || (err; exit 1)`, `useradd` sin `-m`, y `cp skel + chown + chmod 750` incondicionales. Mismo patrón de verificación de mount en el helper `nuevo-alumno.sh`. Versión `2-SetupSOdesdeLiveCD.sh`: `23.3` → `23.6` (intermedias: `23.4` redes de seguridad de mount, `23.5` re-import sin altroot, `23.6` `useradd` sin `-k` — Ubuntu 26.04 rechaza `-k` sin `-m`). **Nota 2026-06-12 (v23.7)**: el flujo de reestructuración y su re-import sin altroot fueron eliminados al pasar a dataset único `rpool/home` — dentro del chroot ya no se crean datasets, así que el problema de la altroot no aplica; solo queda la red de seguridad `mountpoint -q /home`.
- **2026-05-15 — `3-SetupPrimerInicio.sh.log` con cada línea duplicada**: la unidad `3-SetupPrimerInicio.service` tenía `StandardOutput/StandardError=append:$RAIZLOG/$SCRIPT3.log` **además** del `exec > >(tee -a "$FLOG") 2>&1` del propio script → cada línea se grababa dos veces (tee + re-append de systemd al mismo fichero). Pista: la línea previa al `exec` aparece una sola vez. **Fix**: en `2-SetupSOdesdeLiveCD.sh`, la unidad pasa a `StandardOutput=journal`/`StandardError=journal` (único escritor del fichero = el `tee` del script); en `3-SetupPrimerInicio.sh`, `bash "$SCRIPT4" 2>&1 | tee -a "$FLOG"` → `bash "$SCRIPT4"` (el `exec` ya redirige a `$FLOG`).
- **2026-05-15 — Ansible falla con `The module interpreter '/usr/bin/python3.12' was not found`**: `3-SetupPrimerInicio.sh` pasaba `-e ansible_python_interpreter=/usr/bin/python3.12` codificado a fuego; Ubuntu 26.04 «resolute» no trae python3.12 → `ansible-playbook` aborta (`failed=1, ok=0`, rc=127). **Fix**: resolver el intérprete en runtime con `PYINT="$(command -v python3 || echo /usr/bin/python3)"` y pasar `-e "ansible_python_interpreter=$PYINT"`; inventarios `Ubuntu/ansible/*.ini` cambiados a `auto_silent` (Mint/ no se toca).
- **2026-05-15 — `apt update` falla con "file:/cdrom resolute Release no tiene un fichero de Publicación"**: el Live CD añade automáticamente una entrada `deb cdrom:` apuntando al ISO montado en `/cdrom`. El rsync de `1-SetupLiveCD.sh` copia esa entrada al sistema instalado, donde `/cdrom` no existe → `apt update` falla en cada ejecución. **Fix**: nuevo paso "Limpiar fuentes APT del Live CD (cdrom:)" en `2-SetupSOdesdeLiveCD.sh` que (a) borra con `sed` líneas `deb cdrom:` de `/etc/apt/sources.list` y `*.list`, y (b) elimina ficheros `.sources` (DEB822) cuyo `URIs:` apunte a `cdrom:`.
- **2026-05-14 — GDM Greeter arranca el escritorio Ubuntu en lugar del login**: Ubuntu 26.04 introduce el usuario de sistema `gdm-greeter` (uid 60578) separado de `gdm`. GDM lo lanza con `gdm-wayland-session gnome-session` sin `--session=`, así que `gnome-session` lee `/org/gnome/desktop/session/session-name` del dconf del usuario; al no estar fijada, cae al default del sistema (`'ubuntu'`) → carga `ubuntu.session` (`gnome-shell --mode=ubuntu`, escritorio completo) en vez de `gnome-login.session` (`Kiosk=true`, formulario de login). Síntoma: tras instalar el SO, tty1 muestra un escritorio GNOME funcional bajo el usuario `gdm-greeter` sin formulario de login. **Fix**: (1) `session-name='gnome-login'` añadido a `/etc/dconf/db/gdm.d/00-login-screen` + lock en `/etc/dconf/db/gdm.d/locks/00-session-name`; (2) nuevo `/etc/dconf/profile/gdm-greeter` apuntando a `system-db:gdm`; (3) `/var/lib/AccountsService/users/gdm-greeter` con `Session=gnome-login` + `XSession=gnome-login` + `SystemAccount=true`.
- **2026-05-04 — GRUB sin menú visible y sin opción de modo texto**: el timeout era 0 (`GRUB_TIMEOUT_STYLE=hidden`) y solo existía una entrada de arranque. **Fix**: `GRUB_TIMEOUT=5` + `GRUB_TIMEOUT_STYLE=menu` en `/etc/default/grub`; nuevo `/etc/grub.d/11_iac_texto` que genera la segunda entrada `systemd.unit=multi-user.target` en cada `update-grub`.
- **2026-05-03 — Login imposible: `useradd` después del bloque Python de contraseñas**: el bloque Python (línea ~252) corría antes de `useradd`. 'usuario' no existía en `/etc/shadow` → Python imprimía `[WARN]` y continuaba; `useradd` creaba al usuario con contraseña bloqueada (`*`). **Fix**: `useradd` movido antes del bloque Python; `[WARN]` → `[ERR]` + `sys.exit(1)` si el usuario no existe en shadow.
- **2026-05-03 — Contraseñas rechazadas por `pam_pwquality`**: `chpasswd` en Ubuntu 26.04 aplica PAM con mínimo 8 caracteres. 'root' (4) y 'usuario' (7) son rechazadas silenciosamente. **Fix**: Python inline genera hash SHA-512 con `openssl passwd -6` y lo escribe directamente en `/etc/shadow` via regex, sin pasar por PAM.
- **2026-05-03 — GDM Greeter automático en primer arranque**: `3-SetupPrimerInicio.service` llega `After=graphical.target` → tarde para corregir `custom.conf` si casper.service o postinst de gdm3 lo sobreescribieron. **Fix**: nuevo `iac-gdm-noautologin.service` con `Before=display-manager.service` que escribe `custom.conf` en cada arranque antes de que GDM lo lea. **Retirado el 2026-12-08**: el diagnóstico era una hipótesis (nunca se vio `custom.conf` reescrito) y el síntoma volvió el 2026-05-14 con el servicio activo (era el `session-name` del greeter).
- **2026-05-03 — `gnome-initial-setup` lanzado como sesión GDM**: Ubuntu 26.04 necesita `InitialSetupEnable=false` en `custom.conf` y marcadores en `~/.local/share/gnome-initial-setup-done` (ruta nueva ≥ 46) además de `~/.config/`. **Fix**: añadido `InitialSetupEnable=false` a todos los configs GDM; marcadores creados en ambas rutas.
- **2026-05-03 — Auto-login en squashfs rompía Live CD**: escribir `AutomaticLoginEnable=false` en `0a-CreaISO.sh` impedía que casper configurara el auto-login del Live CD en runtime. **Fix**: revertido; el fix correcto es solo en el chroot (`2-SetupSOdesdeLiveCD.sh`).
- **2026-05-02 — Línea `initrd` ausente en grub.cfg (sección 2 de comprobaciones)**: `update-grub` corre antes de que exista el initramfs → grub.cfg sin línea `initrd` → kernel panic `unknown-block(0,0)`. **Fix**: re-ejecutar `update-grub` tras `update-initramfs`; nuevo check en sección 2 de `4-Comprobaciones.sh`.
- **2026-05-02 — Falso positivo NVMe (sección 1)**: `grep -q nvme` coincidía con directorios sin `.ko` real. **Fix**: `grep -qE 'nvme.*\.ko'`.
- **2026-04-30 — Falso positivo casper (sección 5)**: check con `dpkg -l` marcaba error aunque los hooks ya estuvieran borrados del disco. **Fix**: `find` en disco; si no hay ficheros → `[OK]`.
- **2026-04-30 — Falso positivo UUID EFI (sección 3)**: regex `[a-f0-9-]+` truncaba UUIDs FAT con mayúsculas (`68AA-2FED` → `68`). **Fix**: `[a-fA-F0-9-]+`.
