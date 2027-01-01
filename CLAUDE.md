# CLAUDE.md

Guía general para Claude Code (claude.ai/code) sobre **todo** el repositorio
`IAC-IESMHP`. Este fichero describe el **espíritu común** a las cuatro líneas de
despliegue del proyecto y sirve de **índice**; el detalle de cada una vive en su
propio `CLAUDE.md` (mapa al final).

## ⛔ Gestión de git — NO la hagas tú (regla del propietario)

**NUNCA** ejecutes operaciones de git que modifiquen el repositorio o el remoto:
nada de `git add`, `git commit`, `git push`, `git reset`, `git checkout` para
cambiar de rama, crear ramas, etc. **El propietario (Víctor) sube SIEMPRE él mismo
los cambios de código a GitHub.**

- Limita tu trabajo a **crear/editar ficheros** en el árbol de trabajo. Deja los
  cambios **sin commitear**; ya los revisará y subirá él.
- Puedes usar git en **solo lectura** si lo necesitas para diagnosticar
  (`git status`, `git log`, `git diff`), pero **sin** modificar nada.
- Si crees que hace falta un commit/push, **dilo y para**; no lo hagas.

> Nota histórica: en una sesión previa (24/06/2026) sí se hicieron commits/push
> de los arreglos de `W11/ISO/0b-GitHub.ps1`. A partir de ahí el propietario pidió
> expresamente que **no** se gestione git. Respétalo.

## ⛔ Otros equipos — NUNCA los toques tú (regla del propietario, 25/10/2026)

**NUNCA** hagas comprobaciones ni operaciones en **otros equipos** (los del aula,
servidores, NAS, máquinas de alumnos...): nada de `ssh`, `scp`, `ping`,
`ansible`/`ansible-playbook` contra inventarios reales, `vmrun` sobre máquinas
de otros, `rsync`, `curl` a equipos de la red, etc. Tu trabajo y tus pruebas se
quedan en **este equipo** (el del propietario) y, como mucho, en las máquinas
virtuales de prueba que crees tú aquí mismo.

- Para probar playbooks usa `localhost`/`--connection=local`, inventarios falsos
  con `ansible_connection=local`, o un `ansible-playbook` falso que solo muestre
  los argumentos. **No** pongas en esos inventarios IPs que puedan existir en la
  red del centro (toda la `10.x.x.x`); usa solo `ansible_connection=local`.
- Si una comprobación necesita otro equipo, **dilo y para**: da al propietario
  el comando exacto para que lo ejecute él y te pegue el resultado.
- Solo con permiso **expreso y puntual** del propietario puedes conectarte a
  **UN SOLO equipo** para **UNA prueba concreta**. Ese permiso no vale para
  otras pruebas, otros equipos ni otras sesiones.
- Leer los logs que el propietario genera en este equipo (p. ej.
  `~/.local/state/IAC-IESMHP/*.log`) sí está permitido: es solo lectura local.

---

## 🖥️❌ Requisito principal: TODO debe funcionar SIN MONITOR (headless)

**Característica principal del proyecto**: el despliegue completo tiene que
terminar en un equipo **sin monitor conectado** (sin teclado ni ratón), igual que
con monitor. En el aula los equipos se despliegan en serie, por red o en remoto, y
**no hay nadie delante**. Si algo solo avanza cuando se enchufa una pantalla, es un
**bug**, no un detalle.

Cualquier cambio, en **cualquier línea** (Mint, Ubuntu, ThinStation, W11), debe
revisarse contra estas reglas:

1. **Nada en la cadena puede depender de la parte gráfica.** No ordenes servicios
   después de `graphical.target`, `display-manager.service` ni de una sesión de
   usuario iniciada. Sin monitor, GDM/gnome-shell (Wayland) puede no terminar de
   arrancar y **nunca** llegar a `graphical.target`. Usa
   `After=network-online.target` (+ `WantedBy=multi-user.target`). Tampoco pongas
   `After=graphical.target` con `WantedBy=multi-user.target`: además, forma un
   ciclo de ordenación.
2. **Lo gráfico solo es opcional.** Avisos, ventanas `zenity`/`notify-send` y
   fondos solo se muestran si hay sesión gráfica (`loginctl`); si no la hay, el
   script **sigue igual**. Nunca debe bloquearse esperando a una pantalla o a un clic.
3. **Acceso remoto lo antes posible.** SSH (o el equivalente en Windows) debe estar
   **instalado y habilitado desde el primer arranque de cada fase**, antes de
   cualquier paso que pueda quedarse colgado. Es la única forma de diagnosticar un
   equipo sin monitor.
4. **Ninguna pregunta interactiva en la cadena automática**: nada de `read -p`,
   confirmaciones ni asistentes de bienvenida. El stdin de los scripts va a
   `/dev/null`. Las únicas excepciones son las herramientas que lanza a mano el
   operador, como `grub-nfs-live.sh`.
5. **Los logs van a fichero/journal, no solo a pantalla**, para poder consultarlos
   por SSH (`/var/log/IAC-IESMHP/...`, `journalctl`, `.log` junto al script en W11).
6. **Arranque sin esperas infinitas.** GRUB/Plymouth/BIOS no pueden quedarse
   esperando una tecla (cuidado con `recordfail`, `GRUB_TIMEOUT=-1`, `splash`
   sin salida de vídeo, avisos de la BIOS por "no keyboard").
7. **Validación**: un cambio no está terminado hasta probarlo **sin monitor**,
   además de en la VM. Al diagnosticar un fallo que "se arregla al conectar el
   monitor", sospecha primero de una dependencia gráfica.

> **Caso real (2026-10-05, Ubuntu 26.04)**: sin monitor, tras el primer reinicio SSH
> daba `Connection refused` y la instalación no seguía. Al conectar el monitor,
> seguía sola. Causa: `3-SetupPrimerInicio.service` tenía `After=graphical.target`
> y `openssh-server` solo se instalaba en ese script 3. **Fix** (v23.10 de
> `2-SetupSOdesdeLiveCD.sh`, **comprobado que funciona**): unidad solo con
> `After=network-online.target` + `openssh-server` instalado y habilitado ya en el
> chroot. Detalle en `Ubuntu/RegistroDeCambios/20261005-Cambios.md`.

---

## Propósito del proyecto

**Infraestructura como código (IAC) para el IES Miguel Herrero (Torrelavega)**:
automatizar el despliegue y la configuración de los equipos de las aulas **sin
intervención manual**. Para cada sistema operativo se genera una **imagen de
instalación personalizada** que, al arrancar, deja la máquina lista de principio a
fin: particiona, instala el SO, le pone nombre e IP, instala el software del aula y
aplica la configuración.

El repositorio **ya no es solo Ubuntu**: aloja **cuatro líneas de despliegue** que
comparten la misma filosofía y estructura, cada una con su propio `CLAUDE.md`:

| Línea | Carpeta | Sistema | Rol en el proyecto |
|-------|---------|---------|--------------------|
| **Mint** | [`Mint/`](Mint/CLAUDE.md) | Linux Mint Cinnamon 22.x | **Primera generación** (versión previa). De aquí evolucionó el resto; sigue como referencia/legacy. |
| **Ubuntu** | [`Ubuntu/`](Ubuntu/CLAUDE.md) | Ubuntu 26.04 Desktop | **Línea Linux actual**, la más desarrollada (ZFS, GDM 26.04, RegistroDeCambios vivo). |
| **ThinStation** | [`ThinStation/`](ThinStation/CLAUDE.md) | ThinStation-NG 7.2 | **Cliente ligero** RDP en modo kiosco. No instala SO: arranca de ISO/USB/PXE en RAM. En uso real en aulas ESO/Bachillerato. |
| **W11** | [`W11/ISO/`](W11/ISO/CLAUDE.md) | Windows 11 | **ISO desatendida** de Windows: instala + software en local (winget/choco) + Ansible como mantenimiento. |

**Metodología de trabajo** (común a todas): el usuario **arranca la imagen en una
máquina virtual (VMware)**, recoge los logs y los pega aquí para diagnosticar fallos
y optimizar el proceso. Solo cuando funciona en VM se prueba en hardware real.

---

## El patrón común (espíritu del proyecto)

Aunque cada SO tiene sus particularidades, **todas las líneas comparten el mismo
esqueleto**. Entenderlo es la clave para moverse por cualquiera de ellas:

### 1. Imagen autodesplegable construida en Linux
Un script **`0…CreaISO`** corre en un equipo de desarrollo Linux y produce la imagen
personalizada (ISO con `xorriso`). En Linux/W11 inserta un **answer file** y/o
**autostart** para que la imagen arranque y se configure sola; ThinStation, al ser
cliente ligero, **compila** la imagen entera (Fedora + `./build`) y no instala nada
en disco.

### 2. Bootstrap desde GitHub + cadena de scripts numerados
La imagen arranca y, en el primer arranque/sesión, un script **`0b-GitHub`** clona
el repo desde GitHub y lanza una **cadena de scripts numerada** que va de menor a
mayor: *crear → clonar → particionar/instalar → configurar el SO → primer arranque
→ comprobaciones*. Los números son consistentes entre Mint, Ubuntu y W11 (varía el
lenguaje: Bash en Linux, PowerShell en Windows). El repo se clona en
`/opt/IAC-IESMHP` (Linux) o `C:\Program Files\IAC-IESMHP` (Windows).

### 3. Única fuente de verdad para las variables
Cada línea centraliza sus rutas y constantes "mágicas" en **un solo fichero** que
los demás scripts cargan (`source` / `dot-source`): **`comun.sh`** (Linux) /
**`comun.ps1`** (Windows). Define `GITHUB_USER`/`REPO`, rutas del proyecto, ficheros
de datos y redes/proxy de aula. **Para cambiar una ruta, se edita solo ese fichero**
(excepción inevitable: `0b-GitHub`, que corre antes de clonar y duplica
`GITHUB_USER`+`REPO`).
> Como `comun.*` y los scripts se clonan desde GitHub, hay que **commit+push a
> `main` ANTES de generar/arrancar una imagen** o el equipo clonará una versión vieja.

### 4. Identidad del equipo: `macs.csv` + IP estática
Un único **`macs.csv`** en la raíz del repo mapea cada equipo. Formato:
`MAC, Equipo, IPf, Comentario` (líneas que empiezan por `#` son comentarios). Por la
**MAC** se asigna el **nombre** (`prefijo-NN`, reservando `-00` para el equipo de
profesor) y, si la interfaz está en DHCP, se convierte a **IP estática** conservando
máscara/gateway/DNS y cambiando solo el último octeto por `IPf`. Lo aplica el paso
de "primer arranque" (`NombreIP.sh` en Linux, bloque equivalente en `1-Setup.ps1`).

### 5. Detección de aula por IP (3er octeto)
La red del centro codifica el aula en el **tercer octeto**: `10.0.72.x` → **IABD**,
`10.0.32.x` → **SMRD/SMRV**. Se usa para fijar el **proxy de aula**
(IABD `10.0.72.140:3128`, SMRD `10.0.32.119:3128`) en apt/winget/choco y para
decidir servidor vs. cliente NFS. El equipo `-00` suele ser el servidor del aula.

### 6. Configuración post-instalación con Ansible
Tras instalar el SO, la cadena lanza **Ansible** (`roles.yaml`) para instalar el
software y configurar el equipo. Convenciones compartidas por Ubuntu y W11:
- **Un rol por programa**, con su versión del aula en `defaults/` y **su propio
  `CLAUDE.md`** por rol.
- **`roles.yaml` maestro** con detección de aula en `pre_tasks` y **tolerancia a
  fallos**: si un rol falla, se anota y se sigue con el resto (no aborta).
- Cada rol lleva **su nombre como tag** para instalar un solo programa
  (`--tags chrome`).
- En Linux Ansible corre **en local** en el primer arranque; en W11 el mismo
  software se instala **en local sin Ansible** (winget+choco desde la ISO) y Ansible
  por SSH queda como vía de mantenimiento.

### 7. Robustez, logs y registro de cambios
- **Supervivencia a reinicios**: la fase larga (Windows Update, upgrades) usa una
  **máquina de estados** que sobrevive a los reinicios (W11: autologon + tarea de
  reanudación + fase en registro; Linux: servicio systemd oneshot que se
  autodeshabilita y centinela `Correcto` que decide si reiniciar o esperar).
- **Logs**: cada script deja su `.log` (al lado del script en W11, en
  `/var/log/IAC-IESMHP/<Distro>/` en Linux). Útiles como primer análisis al pegar.
- **RegistroDeCambios**: los cambios de cada sesión se documentan en
  `<Distro>/RegistroDeCambios/YYYYMMDD-Cambios.md` (con hora). **Consúltalo antes de
  tocar un script** para no repetir correcciones que ya se probaron.

---

## Protocolo de diagnóstico (al pegar un log)

1. Identifica la **línea** (Mint/Ubuntu/ThinStation/W11) y lee su `CLAUDE.md`.
2. Lee el **RegistroDeCambios** más reciente de esa línea (qué se tocó por última vez).
3. Lee el log o el script de comprobaciones (`4-Comprobaciones.sh` en Linux).
4. **Cruza cada error con los falsos positivos conocidos** documentados en el
   `CLAUDE.md` de la línea — muchos `[ERR]` son del propio script de diagnóstico.
5. Si el error es real, localiza la **línea exacta** del script que lo genera y
   propón el **cambio mínimo**.
6. Documenta el fix en `<Distro>/RegistroDeCambios/YYYYMMDD-Cambios.md` (con la hora).

---

## Aulas y hardware

| Aula | Red (3er octeto) | Notas |
|------|------------------|-------|
| **IABD** | `10.0.72.x` | Aula CEIABD. Proxy `10.0.72.140:3128`. |
| **SMRD / SMRV** | `10.0.32.x` | Proxy `10.0.32.119:3128`. |
| **Distancia** | — | `/` ext4 + `/home` en ZFS (`rpool` con dedup) en el NVMe grande; sin `/datos`. |

Particionado por perfil (línea Ubuntu; detalle en [`Ubuntu/CLAUDE.md`](Ubuntu/CLAUDE.md)):

| Perfil | Disco pequeño | Disco grande |
|--------|---------------|--------------|
| Distancia | NVMe 0.5 TB (EFI 1G + swap 16G + `/` ext4 resto) | NVMe 2.0 TB (ZFS `rpool` → `/home`, dedup) |
| CEIABD | NVMe 0.5 TB (EFI+swap+`/` ext4 + `rpool` ZFS) | SDA 1.0 TB (ZFS `tank` → `/datos`) |

---

## Ficheros de datos compartidos (raíz del repo)

- **`macs.csv`** — mapeo `MAC, Equipo, IPf, Comentario` de **todos** los equipos.
  Lo consumen las cuatro líneas para nombre + IP estática.
- **`Autorizados.txt`** — claves SSH públicas autorizadas (root/usuario/Administrador).
- **`README.md`** — instrucciones mínimas de clonado.
- **`Reclona-IAC-IESMHP.sh`** — re-clona `/opt/IAC-IESMHP` (local o por inventario Ansible); ver abajo.

> Los fondos de escritorio, logos Plymouth e imágenes del IES viven dentro de cada
> línea (p. ej. `Ubuntu/ISO/26.04/imagenesIES/`, `ThinStation/imagenes/`), **no** en
> la raíz.

## Script de la raíz: `Reclona-IAC-IESMHP.sh`

Borra `/opt/IAC-IESMHP` y lo vuelve a clonar de GitHub, en el equipo local o en
todos los de un inventario Ansible. Herramienta manual, fuera de la cadena
automática. Al estar en la raíz, se conserva en todos los equipos (el
sparse-checkout siempre deja los ficheros raíz).

```bash
cd /opt/IAC-IESMHP
sudo bash Reclona-IAC-IESMHP.sh                                    # equipo local
bash Reclona-IAC-IESMHP.sh /opt/IAC-IESMHP/Ubuntu/ansible/equiposIABD.ini          # aula
bash Reclona-IAC-IESMHP.sh /opt/IAC-IESMHP/Ubuntu/ansible/equiposIABD.ini -l IABD-05  # un equipo
bash Reclona-IAC-IESMHP.sh /opt/IAC-IESMHP/Ubuntu/ansible/equiposIABD.ini \
                           /opt/IAC-IESMHP/Ubuntu/ansible/equiposSMRD.ini       # varias aulas
FORKS=20 bash Reclona-IAC-IESMHP.sh <inventario>                   # más equipos en paralelo
./Reclona-IAC-IESMHP.sh --help          # ayuda (también -? y --ayuda)
```

- Clona primero en `/opt/IAC-IESMHP.nuevo`; solo si sale bien vacía el
  contenido de `/opt/IAC-IESMHP` y mete dentro el clon nuevo. Si falla la red,
  el equipo conserva su copia. El directorio en sí no se borra, así que una
  terminal que esté dentro sigue viendo el repo sin hacer `cd`.
- Equipo `controlubuntu`: repo completo. Resto: `git sparse-checkout set <SO>`
  según `/etc/os-release` (`ubuntu`→`Ubuntu`, `linuxmint`→`Mint`); SO
  desconocido → repo completo con aviso. Para volver a tenerlo todo en un
  equipo: `git -C /opt/IAC-IESMHP sparse-checkout disable`.
- Admite **varios inventarios** separados por espacios: lanza Ansible una vez por
  cada uno (en orden, cada uno con sus `[all:vars]`; si uno falla sigue con el
  siguiente) y al final saca el total de todos.
- Los argumentos tras los inventarios (desde el primero que empieza por `-`) se
  pasan a `ansible` (`-l`, `-v`...), a todos los inventarios.
- Con inventario, en pantalla sale **una línea por equipo** (`OK` o `ERROR` con el
  motivo: «no responde por SSH» o la línea `[ERR]` del script) y un total. La
  salida completa de Ansible queda en
  `/var/log/IAC-IESMHP/Reclona-IAC-IESMHP-inventario.log` (se vacía al empezar y
  lleva una cabecera `===== <inventario> =====` por cada uno). Usa el callback `tree` de ansible-core (`-t`). Código de salida 1 si
  algún equipo da ERROR.
- Log local: `/var/log/IAC-IESMHP/Reclona-IAC-IESMHP.log`. Sin preguntas (headless).

---

## Mapa de los `CLAUDE.md` del repositorio

Cuando trabajes en una parte concreta, **lee primero su `CLAUDE.md`** (es la fuente
de verdad; este fichero raíz solo da el contexto general):

- **Por línea de despliegue**
  - [`Mint/CLAUDE.md`](Mint/CLAUDE.md) — ISO Mint 22.x, control de aulas (Wake-on-LAN), Ansible Mint.
  - [`Ubuntu/CLAUDE.md`](Ubuntu/CLAUDE.md) — ISO Ubuntu 26.04, particionado/ZFS, GDM, falsos positivos, ZFS-operación.
  - [`ThinStation/CLAUDE.md`](ThinStation/CLAUDE.md) — compilación en Fedora, imagen universal BIOS+UEFI, RDP kiosco.
  - [`W11/ISO/CLAUDE.md`](W11/ISO/CLAUDE.md) — ISO desatendida de Windows 11, `autounattend.xml`, máquina de estados, `comun.ps1`.
- **Ansible (post-instalación)**
  - [`Ubuntu/ansible/CLAUDE.md`](Ubuntu/ansible/CLAUDE.md) y un `CLAUDE.md` por rol en `Ubuntu/ansible/roles/<rol>/`.
  - [`W11/ansible/CLAUDE.md`](W11/ansible/CLAUDE.md) (Ansible por SSH→PowerShell) y un `CLAUDE.md` por rol en `W11/ansible/roles/<rol>/`.
  - `Ubuntu/ansible/rolesUsuario/CLAUDE.md` — configuración por usuario (no root), en construcción.
- **Utilidades**
  - [`Ubuntu/ISO/26.04/utiles/ArranquePorNFS/CLAUDE.md`](Ubuntu/ISO/26.04/utiles/ArranquePorNFS/CLAUDE.md) — reinstalar por red: arrancar el Live de Ubuntu desde un NFS del NAS, reescribiendo el GRUB de un equipo ya instalado (`grub-nfs-live.sh`, en remoto por SSH) o con un USB/ISO UEFI de arranque por NFS (`crea-iso-arranque-nfs.sh`). Herramientas manuales, fuera de la cadena automática.
  - [`Ubuntu/utilesUbuntuControl/CLAUDE.md`](Ubuntu/utilesUbuntuControl/CLAUDE.md) — control de aulas ya desplegadas desde una VM: encender (WoL) / apagar IABD y SMRD, Ansible ad-hoc, y `EnciendeAlumno.py` (encendido del equipo propio por SSH + AD). Fuera de la cadena automática.
  - [`Ubuntu/utilesUbuntuControl/root/Monitor/CLAUDE.md`](Ubuntu/utilesUbuntuControl/root/Monitor/CLAUDE.md) — monitor de conexiones de SMRD e IABD desde la VM de control: recoge por SSH (solo lectura) a las 11:00 y 18:00, recupera por WoL a las 05:10 los equipos no leídos y genera CSV + Excel de uso por usuario (RDP, SSH, local). Fuera de la cadena automática.
  - [`Ubuntu/utilesUbuntuControl/Supervision/CLAUDE.md`](Ubuntu/utilesUbuntuControl/Supervision/CLAUDE.md) — supervisión del aula desde el Ubuntu del profesor: mosaico con las pantallas de los alumnos en modo RDP y en Ubuntu instalado.
  - [`Ubuntu/utilesUbuntuControl/controlWeb/CLAUDE.md`](Ubuntu/utilesUbuntuControl/controlWeb/CLAUDE.md) — web para encender los equipos desde el navegador (y apagarlos, los profesores), en contenedores en la VM de control. En pruebas: solo entran el propietario y `smrv30`.
  - [`Ubuntu/ISO/26.04/utiles/OneDriveAW11/CLAUDE.md`](Ubuntu/ISO/26.04/utiles/OneDriveAW11/CLAUDE.md) — uso personal: OneDrive de una VM W11 en Ubuntu por SSH/SFTP; script `MapeaOneDriveSSH.sh` (rclone + cron, desactivado) frente a marcador de Archivos (en evaluación). Fuera de la cadena automática.
  - [`W11/Utiles/Compacta/CLAUDE.md`](W11/Utiles/Compacta/CLAUDE.md) — limpieza dentro de la VM (`LimpiaW11.ps1`) + compactado del VMDK en el host (`CompactaW11.sh`).

> **Estado vigente de cada rol Ansible** (activo / comentado / legacy): la tabla del
> `CLAUDE.md` de cada `ansible/`; la fuente de verdad última es su `roles.yaml`.
