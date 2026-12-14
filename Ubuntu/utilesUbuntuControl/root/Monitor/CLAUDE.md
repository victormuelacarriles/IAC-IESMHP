# CLAUDE.md — `Ubuntu/utilesUbuntuControl/root/Monitor/`

**Monitor de conexiones de las aulas SMRD e IABD.** La VM de control
**controlubuntu (`10.0.32.252`)** entra por SSH (como root, solo lectura) en los
equipos de las aulas, recoge sus registros de acceso y genera CSV y un Excel en el
que se elige un usuario y se ve **cuántas conexiones ha hecho y cuánto tiempo**,
por tipo de acceso y por equipo. Contexto general en [`../../CLAUDE.md`](../../CLAUDE.md).

Nació del análisis RDP manual del 12/12/2026 (`~/Problemas/RDPanalisis/` en SMRD-18)
y de su especificación (`ESPECIFICACION_recogida_conexiones.md`). Montado el
2026-12-14. **No forma parte de la cadena de instalación**; la carpeta se llama
`root/` porque todo corre como **root** en la VM.

| Tipo de acceso | Qué es |
|---|---|
| `rdp` | Escritorio remoto de GNOME (3389). Dos medidas: **conectado** (exacto) y **sesión abierta**. |
| `ssh` | Sesiones SSH (22). |
| `local_grafico` | Inicio de sesión en GDM delante del equipo. |
| `local_texto` | `login` en tty1–tty6. |

**Por qué hace falta**: el journal de los equipos solo guarda 2–4 semanas
(`SystemMaxFiles=100`, 60 ficheros se los comen los journals de usuario). Si no se
recoge con regularidad, se pierde. wtmp llega hasta la instalación, pero es menos preciso.

---

## Estructura

```
Monitor/
├── CLAUDE.md                     ← este fichero
├── ConfiguraMonitor/             ← prepara la VM (se lanza UNA vez, o tras git pull)
│   ├── ConfiguraMonitor.sh       ← lanza 1..5 en orden (sudo; idempotente)
│   ├── 1-Paquetes.sh             ← python3, python3-openpyxl, wakeonlan, ssh, gzip...
│   ├── 2-CarpetasYConfig.sh      ← grupo iac-monitor, /srv/conexiones (2750), monitor.conf
│   ├── 3-AccesoSSH.sh            ← clave de root, ¿está en Autorizados.txt?, known_hosts propio
│   ├── 4-Temporizadores.sh       ← timers systemd + logrotate
│   ├── 5-Comprueba.sh            ← comprobación local (no conecta con ningún equipo)
│   ├── PruebaAcceso.sh           ← MANUAL: "ssh root@equipo true" a todos los encendidos
│   ├── DesinstalaMonitor.sh      ← quita timers (los datos se quedan salvo --borra-datos)
│   └── monitor.conf.plantilla    ← plantilla de /etc/IAC-IESMHP/monitor.conf
└── Scripts/                      ← el sistema de monitorización
    ├── comun-monitor.sh          ← ÚNICA fuente de verdad de rutas y constantes (MON_*)
    ├── moncomun.py               ← común Python: inventario (macs.csv), usuarios (EnciendeAlumno.py)
    ├── recoge.sh                 ← recogida (pasadas 11/18/05/manual) + llama a procesa e informe
    ├── remoto-recoge.sh          ← se ejecuta DENTRO de cada equipo (ssh ... bash -s), solo lectura
    ├── procesa.py                ← bruto/ -> procesado/*.csv
    ├── informe.py                ← procesado/ -> informes/*.xlsx
    ├── importa-historico.py      ← mete en bruto/ la recogida manual del 12/12/2026
    ├── purga.sh                  ← retención (semanal)
    └── estado.sh                 ← vista rápida por SSH: última lectura de cada equipo
```

Datos (en la VM, **fuera del repo**):

```
/srv/conexiones/                  2750 root:iac-monitor (datos personales, §Protección de datos)
├── inventario.csv                equipo,aula,ip,mac,broadcast (se regenera desde macs.csv en cada pasada)
├── estado/
│   ├── pasadas.csv               fecha,pasada,equipo,aula,resultado,despertado,apagado,eventos,detalle
│   ├── known_hosts               claves de host de los equipos (propio del monitor)
│   └── equipos/<EQ>.epoch_remoto | .ultima_ok | .wol_fallos
├── bruto/<EQ>/<AAAA-MM-DD_HHMM>_<pasada>/
│   ├── meta.txt                  hostname, epoch_remoto, boot_id, uptime, pasada, despertado...
│   ├── journal.json.gz           journal incremental (journalctl -o json, campos mínimos)
│   ├── boots.json / boots.txt    journalctl --list-boots (JSON y texto)
│   ├── wtmp.gz                   copia completa de /var/log/wtmp
│   └── ahora.txt                 loginctl + ss + uptime en el momento de la recogida
├── procesado/                    sesiones.csv, conexiones_rdp.csv, equipos.csv, avisos.csv
├── informes/Conexiones_aulas_<AAAA-MM-DD>.xlsx  (+ enlace Conexiones_aulas_ultimo.xlsx)
└── tmp/
```

Logs: `/var/log/IAC-IESMHP/Monitor/{recoge,purga,ConfiguraMonitor}.log` (`2750
root:iac-monitor`, logrotate semanal, 12 copias) y `journalctl -u 'iac-monitor-*'`
(este necesita root o los grupos `adm`/`systemd-journal`).

**Quién puede leer datos, Excel y logs**: root y los miembros del grupo `iac-monitor`.
`ConfiguraMonitor.sh --usuario X` **añade** a X (no quita a los que ya están); hay que
lanzarlo una vez por usuario, o usar `sudo gpasswd -a X iac-monitor`. Quitar a alguien:
`sudo gpasswd -d X iac-monitor`. Ver quién está: `getent group iac-monitor`.

---

## Puesta en marcha en la VM (lo hace el propietario)

```bash
cd /opt/IAC-IESMHP && git pull           # controlubuntu tiene el repo completo
M=/opt/IAC-IESMHP/Ubuntu/utilesUbuntuControl/root/Monitor

# 1. Configurar (paquetes, carpetas, clave, timers). --usuario: quién puede leer los datos
sudo bash $M/ConfiguraMonitor/ConfiguraMonitor.sh --usuario <profesor>
#    (--sin-temporizadores para probar a mano antes de dejarlo automático)

# 2. Comprobar que root entra en los equipos encendidos (solo ejecuta "true")
sudo bash $M/ConfiguraMonitor/PruebaAcceso.sh

# 3. Primera recogida a mano: pide el journal ENTERO a los encendidos (no enciende nada)
sudo bash $M/Scripts/recoge.sh
sudo bash $M/Scripts/estado.sh

# 4. (Opcional) meter lo recogido a mano el 06/12 y 12/12 (está en SMRD-18):
#    scp -r SMRD-18:~/Problemas/RDPanalisis/2026-12-12/{logs_combinados,wtmp} /root/historico/
sudo bash -c "source $M/Scripts/comun-monitor.sh && python3 $M/Scripts/importa-historico.py \
     --logs /root/historico/logs_combinados --wtmp /root/historico/wtmp --hora 2026-12-12T18:46:26+01:00"
sudo bash $M/Scripts/recoge.sh --solo-informe
```

`3-AccesoSSH.sh` avisa si la clave pública de root **no está en `Autorizados.txt`**.
Si la VM ya apaga equipos por SSH con otra clave (la del cron de
`ApagaEquiposSinConexion.sh`), basta con poner esa en `MON_CLAVE_SSH` de
`/etc/IAC-IESMHP/monitor.conf`.

Uso manual de la recogida:

```bash
recoge.sh --pasada 11|18|05|manual [--equipos SMRD-03,IABD-01] [--sin-apagar]
          [--sin-informe] [--solo-informe] [--completo] [--paralelo N]   # --help: ayuda
# --completo: pide el journal ENTERO (no solo lo nuevo). Usarlo tras cambiar MON_IDENTIFICADORES.
```

---

## Planificación (timers systemd, `4-Temporizadores.sh`)

| Timer | Hora | Qué hace |
|---|---|---|
| `iac-monitor-11.timer` | 11:00 | `recoge.sh --pasada 11`: **solo equipos encendidos**. No enciende ni apaga. |
| `iac-monitor-18.timer` | 18:00 | Igual, a las 18:00. |
| `iac-monitor-05.timer` | **05:10** | `--pasada 05`, recuperación: despierta por WoL los equipos **sin lectura OK en las últimas `MON_HORAS_RECUPERACION` (20) h**, los lee y apaga **solo los que ha encendido ella**. |
| `iac-monitor-purga.timer` | dom 04:30 | `purga.sh` (retención). |

Unidad común: `iac-monitor-recoge@.service` (oneshot, `After=network-online.target`,
sin nada gráfico). Tras cada pasada se regeneran CSV y Excel (tarda ~1 s).

**Convivencia con el apagado programado** (`ControlSMRD/ApagaEquiposSinConexion.sh`,
cron 01, 03, 05, 07, 21 y 23 h): 11 y 18 son horas pares, así que no chocan. La
recuperación va a las **05:10** para no coincidir con el apagado de las 05:00, y
apaga ella misma lo que enciende, sin esperar al de las 07:00. Las conexiones de
la propia recogida vienen de `.252`, que el apagado ignora.

### Pasada 05: reglas de seguridad

- **Nunca apaga un equipo que ya estaba encendido.** Primero mira si responde; si
  responde, solo lo lee. Al terminar, `apaga_si_libre` comprueba en el equipo que
  su `uptime` es **menor** que el tiempo transcurrido desde el WoL (no depende del
  reloj de cada máquina) y que no hay conexiones SSH/3389 establecidas desde fuera
  de `MON_IP_CONTROL`. Si no se cumple, no lo apaga (`ESTABA_ENCENDIDO` / `OCUPADO`).
- WoL con `wakeonlan -i <broadcast del aula> <MAC de macs.csv>`, con un segundo
  intento a los 60 s y espera de hasta `MON_ESPERA_WOL` (240 s) a que abra el 22.
- Si no arranca, se apunta `no_arranca` y se suma un fallo. Tras
  `MON_WOL_FALLOS_MAX` (3) fallos seguidos solo se reintenta el día
  `MON_WOL_DIA_SEMANAL` (7 = domingo): `omitido_wol`. Es el caso de **SMRD-09,
  -12 y -17** (no arrancan por WoL desde el 06/12). Al primer arranque correcto el
  contador vuelve a 0.

Resultados posibles en `pasadas.csv`: `ok`, `apagado` (11/18: no responde),
`error` (con detalle), `no_arranca`, `omitido_reciente` (05: ya se leyó hace poco)
y `omitido_wol`.

---

## La recogida (`recoge.sh` + `remoto-recoge.sh`)

- Equipos de `macs.csv` cuyo prefijo está en `MON_AULAS` (`SMRD`, `IABD`) → **40
  equipos**. IP = `MON_RED_<AULA>.<IPf>`. Hasta `MON_PARALELO` (10) a la vez;
  `flock` impide dos pasadas simultáneas.
- "Encendido" = responde el puerto 22 en 3 s (`/dev/tcp`, sin `ping`).
- Una sola conexión SSH por equipo: `ssh root@ip nice -n 19 ionice -c2 -n7 bash -s
  -- <desde> <ids> < remoto-recoge.sh`. Usa `BatchMode=yes`, `ConnectTimeout=8`,
  `timeout 240` y `StrictHostKeyChecking=accept-new` con un `known_hosts` propio:
  acepta equipos nuevos, pero si la clave de un equipo **cambia** (reinstalación)
  falla y lo avisa. Se arregla con `ssh-keygen -f /srv/conexiones/estado/known_hosts
  -R <ip>`.
- **`remoto-recoge.sh` no escribe nada en el equipo**: lo emite todo por stdout en
  secciones `@@IAC <nombre>` + base64 en una línea, y termina con `@@IAC FIN`. Si
  falta `FIN`, la recogida se da por mala (`error`) y no se guarda nada.
- **Journal incremental**: `--since @<epoch_remoto de la recogida anterior − 60 min>`
  (`MON_SOLAPE_MIN`). El epoch es el **del equipo** (`date +%s` remoto), así que un
  reloj desfasado no abre huecos. El solape se deduplica en `procesa.py` por
  (`_BOOT_ID`, `__REALTIME_TIMESTAMP`, identificador, PID, mensaje). Se eligió esto
  y no `--after-cursor` porque un cursor rotado obliga a casos especiales; con
  `--since` el hueco se detecta comparando fechas.
- Filtrado por identificador (`-t`, `MON_IDENTIFICADORES`), **nunca por grep de
  texto**. ⚠ **PAM de GDM registra con `SYSLOG_IDENTIFIER=gdm-password]`, CON el
  corchete** (en `short-iso` sale `gdm-password][PID]`). Con `-t gdm-password` no
  llega **ninguna** sesión RDP ni local gráfica. Por eso la lista lleva las dos formas
  y `procesa.py` quita el `]` final. Pasó en la primera recogida real (14/12): 0
  conexiones RDP. Arreglado; después hay que recoger una vez con `--completo`. (en el primer análisis `sbkeysync` metió 50 000 líneas). Solo se piden
  `MESSAGE`, `SYSLOG_IDENTIFIER`, `SYSLOG_PID`, `_PID` y `_COMM`, más los campos fijos
  `__CURSOR`, `__REALTIME_TIMESTAMP` y `_BOOT_ID`.
- La **primera** recogida de un equipo pide su journal entero (lo que conserve: 2–4
  semanas).

---

## El procesado (`procesa.py`)

Reprocesa **todo** `bruto/` en cada pasada (barato: ~0,4 s con el histórico de
SMRD). Por equipo, une sus recogidas: eventos deduplicados, arranques unidos por
boot ID (primera/última entrada mín./máx.) y registros wtmp únicos. «Ahora» y el
«arranque actual» salen de la última recogida.

### RDP: conexiones exactas (port de `analiza_rdp_v2.py`)

- Conexión = desde el `[RDP.RDPGFX] CapsAdvertise` del `gnome-remote-desktop-daemon`
  **de la sesión del usuario** hasta `[RDP] Network or intentional disconnect`, el
  cierre de sesión (`pam_unix(gdm-password:session): session closed`) o el apagado.
- Sesión RDP = `pam_sss(gdm-password:auth) … rhost=<IP>` + `session opened`
  (mismo PID).
- Trampas que ya están resueltas (no repetirlas):
  1. El daemon del greeter se reinicia y manda su propio `CapsAdvertise`: un daemon
     sin dueño solo es reconexión si va justo después (≤ 15 s) de una autenticación
     RDP **que no abrió sesión nueva**.
  2. Los PID se repiten entre arranques: la clave es **(`_BOOT_ID`, PID)**.
  3. Reconexión a una sesión abierta antes de que empiece el journal: se crea una
     sesión «previa».
  4. Lo que no se cierra termina con el fin de su arranque (`apagado`). Si es el
     arranque en marcha en la última recogida, termina en la hora de esa recogida
     (`sigue_abierta`) y se recalcula en la siguiente pasada.

### Sesiones de todos los tipos (journal)

`pam_unix(<servicio>:session): session opened/closed for user X`, con la misma clave
(`_BOOT_ID`, PID):

- `gdm-password` / `gdm-autologin` → `rdp` si hay `rhost` (o un daemon de usuario
  casado), o si wtmp tiene un `headless` del mismo usuario ±10 s (de ahí sale la
  IP). Si no, `local_grafico`.
- `sshd` → `ssh`; la IP sale del `Accepted … from <IP>` del mismo PID o, si no lo
  hay, del último `Accepted` del mismo usuario en los 30 s anteriores.
- `login` → `local_texto`.
- `su`, `sudo` y `systemd-user` no cuentan. Se ignoran los usuarios `gdm*`.

### wtmp: solo lo que el journal no cubre

- Un registro wtmp cuenta **solo si empieza fuera de cualquier arranque conocido
  por el journal**: el journal manda. Los arranques que vienen del histórico
  importado solo cubren `rdp` y `local_grafico`, porque esos logs no traían `sshd`.
- `headless` → `rdp`, `pts/N` → `ssh`, `tty1`/`tty2`/`:N` → `local_grafico` y
  otro `ttyN` → `local_texto` (estos dos últimos se marcan como dudosos: wtmp no
  distingue gráfico de texto).
- Cierre: `DEAD_PROCESS` con el mismo PID y línea, del mismo arranque (los PID de
  `USER_PROCESS` solo crecen dentro de un arranque) y antes de 18 h.
- Sin cierre:
  - **RDP**: se estima el siguiente apagado programado del aula (`MON_APAGADO_SMRD`:
    21, 23, 01, 03, 05, 07 h; validado: 57 de 72 exactas, 93 % del tiempo real) →
    `estimado`.
  - **SSH y local**: la imagen **no escribe su cierre en wtmp** (comprobado en
    SMRD-18: cientos de `pts/N` y ningún `DEAD_PROCESS`) → `desconocido`, 0 min.
  - Lo mismo para los equipos de `MON_SIN_APAGADO` (SMRD-18) y las aulas sin
    apagado conocido (`MON_APAGADO_IABD` vacío).

### Categorías: qué es uso real y qué es «sistema»

`categoria` = `alumno` | `profesor` (según `EnciendeAlumno.py`) | `cuenta_local`
(`MON_CUENTAS_LOCALES`) | `otro` | **`sistema`**. Las sesiones `sistema` **no entran
en el Excel**, pero siguen en `procesado/sesiones.csv`. Son `sistema`:

- `root`, o cualquier sesión que venga de `MON_IP_CONTROL` (`.252`: la recogida y
  el apagado programado).
- **Ráfagas automáticas por SSH** (en el histórico de SMRD eran unas 15 000
  sesiones: Ansible de `rolesUsuario` lanzado desde SMRD-18 el 22, 25 y 26/10,
  entrando como cada alumno, con una conexión por tarea):
  - a) cuenta de **alumno** que entra desde `MON_ORIGENES_ADMIN` (`10.0.32.138`);
  - b) 2 o más usuarios **distintos** desde el mismo origen en el **mismo segundo**;
  - c) cadena de ≥ `MON_RAFAGA_SESIONES` (5) sesiones con < 60 s entre cada una.
  
  Las sesiones del **propio profesor** desde SMRD-18 se conservan, con su IP.

Dudosos (columna `dudoso`/`motivo` y hoja Avisos):

- Sesión RDP sin conexión del cliente (no llegó a mostrar escritorio: reintentos o
  cuelgues de `amdgpu` en SMRD-04). Cuenta como sesión, pero **no** como conexión.
- Dos usuarios que entran por RDP en el mismo segundo y equipo (SMRD-08, 30/11
  16:07): el reparto puede estar cruzado.

Avisos (`avisos.csv`): `sin_datos` (nunca leído), `sin_leer` (≥ 2 días),
`no_arranca`/`omitido_wol`/`error` (última pasada), `hueco_journal` (el journal
más antiguo de una recogida es posterior a la anterior: se perdió algo),
`nombre_distinto` (la IP de un equipo responde con otro `hostname`) y `dudoso`.

### Salidas

`sesiones.csv` y `conexiones_rdp.csv` (mismas columnas):
`aula, equipo, usuario, nombre, categoria, tipo, origen, inicio, fin, minutos,
cierre (cierre_sesion|desconexion|apagado|sigue_abierta|estimado|desconocido),
fuente (journal|wtmp), arranque (_BOOT_ID), dudoso (s/n), motivo`.
Horas en local (`MON_ZONA`, Europe/Madrid). `equipos.csv` da la cobertura de cada
equipo (journal desde/hasta, wtmp desde, última lectura, días sin leer, huecos).

---

## El Excel (`informe.py`)

`informes/Conexiones_aulas_<fecha>.xlsx` (y el enlace `…_ultimo.xlsx`). Necesita
`python3-openpyxl`.

| Hoja | Contenido |
|---|---|
| **Consulta usuario** | Desplegable (B4) «Nombre (usuario)». Tabla por medida (RDP conectado, RDP sesión, SSH, local gráfico, local texto): nº, tiempo (h:mm, min, h), media, la más larga, días distintos, primera, última y sin duración exacta. Desglose por equipo y listas cronológicas (de la más reciente; máx. 300) de conexiones RDP y de sesiones. |
| Resumen usuarios | Una fila por usuario con totales por tipo. |
| Resumen equipos | Cobertura (journal/wtmp desde, última lectura, días sin leer, última pasada) y uso; «Minutos RDP por día» sirve para comparar equipos con periodos distintos. |
| Equipo x Usuario | Minutos de RDP conectado; el recuadro negro marca el equipo asignado. |
| Avisos | Lo de `avisos.csv`, ordenado por gravedad. |
| Cómo se ha medido | Explicación para quien lea el Excel. |
| Conexiones RDP, Sesiones | Datos (sin `sistema`), con autofiltro. |
| Métricas | **Oculta**: agregados por `usuario|medida` que lee «Consulta usuario». |

Solo fórmulas sencillas (INDEX/MATCH, COUNTIFS, SUMIFS): **nada de FILTER, XLOOKUP
ni matrices dinámicas**. Los agregados pesados (días distintos, primera/última y las
claves `usuario#n` de las listas) se calculan en Python y se escriben como valores:
con miles de filas, los SUMPRODUCT/COUNTIF acumulados del Excel antiguo harían que
LibreOffice tardase minutos. Comprobado con LibreOffice 26.8: **0 errores de fórmula**.

---

## Variables (`Scripts/comun-monitor.sh`)

Es la **única fuente de verdad**: los `.py` no tienen rutas propias, leen las
`MON_*` del entorno. Para ejecutar un `.py` a mano: `source comun-monitor.sh`
antes. Ajustes **solo de esta VM** (sin tocar git): `/etc/IAC-IESMHP/monitor.conf`
(se carga al final y sobrescribe; plantilla en `ConfiguraMonitor/`). `MON_CONF` se
puede cambiar desde el entorno, y así se hacen las pruebas.

| Variable | Valor | Para qué |
|---|---|---|
| `MON_DATOS` | `/srv/conexiones` | datos recogidos |
| `MON_LOGS` | `/var/log/IAC-IESMHP/Monitor` | logs |
| `MON_AULAS`, `MON_RED_<AULA>` | `SMRD IABD`, `10.0.32`/`10.0.72` | aulas e IP |
| `MON_IP_CONTROL` | `10.0.32.252` | esta VM (sus sesiones son `sistema`) |
| `MON_ORIGENES_ADMIN` | `10.0.32.138` | desde dónde se lanza Ansible |
| `MON_CLAVE_SSH` | 1ª de `/root/.ssh/id_{ed25519,ecdsa,rsa}` | clave para entrar como root |
| `MON_PARALELO`, `MON_TIMEOUT_EQUIPO` | 10, 240 s | |
| `MON_SOLAPE_MIN` | 60 | solape del `--since` |
| `MON_HORAS_RECUPERACION` | 20 | pasada 05: sin leer desde hace N h → WoL |
| `MON_ESPERA_WOL`, `MON_WOL_FALLOS_MAX`, `MON_WOL_DIA_SEMANAL` | 240 s, 3, 7 | |
| `MON_APAGADO_SMRD` / `_IABD` | `21 23 1 3 5 7` / vacío | estimar el fin de RDP en wtmp |
| `MON_SIN_APAGADO` | `SMRD-18` | no sigue el apagado programado |
| `MON_RAFAGA_SESIONES` | 5 | regla c) de ráfagas |
| `MON_DIAS_CONSERVACION` | 455 | retención (curso + 3 meses) |

`MON_ENCIENDE_ALUMNO`: la copia de `/home/alumno/EnciendeAlumno.py` si existe (es la
que se ejecuta y puede ser más nueva) y, si no, la del repo.

---

## Protección de datos

Lo recogido son **datos personales de alumnos** (horarios, IP de origen, nombre),
solo para **seguimiento docente y diagnóstico técnico**.

- `/srv/conexiones` es `2750 root:iac-monitor` y sus ficheros, `0640` (umask 027).
  Solo root y quien esté en el grupo (`ConfiguraMonitor.sh --usuario`).
- Solo se recogen los identificadores necesarios del journal, no el journal completo.
- En los equipos, solo comandos de lectura. Las únicas acciones con efecto son el
  WoL y el `poweroff` de la pasada 05, y solo sobre los equipos que esa pasada
  ha encendido.
- `purga.sh` (semanal) borra las recogidas y los Excel con más de
  `MON_DIAS_CONSERVACION` días y recorta `pasadas.csv`. Para ahorrar espacio,
  pasados 7 días solo deja la copia de wtmp de la última recogida de cada mes por
  equipo (`procesa.py` une todas las copias).
- No se envía nada a servicios externos.

---

## Diagnóstico rápido (por SSH en la VM)

```bash
sudo bash $M/Scripts/estado.sh             # timers + última lectura/resultado por equipo
sudo bash $M/Scripts/estado.sh SMRD-03     # últimas pasadas de un equipo
tail -n 60 /var/log/IAC-IESMHP/Monitor/recoge.log
systemctl list-timers 'iac-monitor-*';  journalctl -u 'iac-monitor-recoge@*' -n 50
sudo bash $M/ConfiguraMonitor/5-Comprueba.sh
```

| Síntoma en `pasadas.csv` / log | Causa y arreglo |
|---|---|
| `error … Permission denied` | La clave de `MON_CLAVE_SSH` no está en `/root/.ssh/authorized_keys` del equipo: hay que añadirla a `Autorizados.txt` o usar la clave buena en `monitor.conf`. |
| `error clave de host cambiada` | Equipo reinstalado: `ssh-keygen -f /srv/conexiones/estado/known_hosts -R <ip>`. |
| `error tiempo agotado` | Equipo muy cargado o journal enorme en la 1.ª recogida: subir `MON_TIMEOUT_EQUIPO`. |
| `OJO: el equipo dice llamarse …` | La IP de `macs.csv` la tiene otro equipo: revisar `macs.csv`/`NombreIP.sh`. |
| `no_arranca` / `omitido_wol` | WoL sin respuesta: equipo desenchufado o sin WoL en la BIOS. |
| Aviso `hueco_journal` | El journal rotó antes de leerse (equipo apagado mucho tiempo o el WoL falla). |

---

## Pruebas hechas (2026-12-14, en SMRD-18, sin tocar ningún otro equipo)

- **Criterio 5 de la especificación**: el histórico importado (`logs_combinados` del
  12/12) da **exactamente las 207 conexiones** de `conexiones.csv`, fila a fila;
  smrv05 = 33 conexiones / 2584 min; smrv38 = 19 / 1905 min.
- **Criterio 4** (sin duplicados): el journal de SMRD-03 partido en dos recogidas
  «reales» con 6 h de solape da las mismas 22 conexiones.
- `recoge.sh`, pasadas 11 y 05, con un `ssh` y un `wakeonlan` **falsos**. El `ssh`
  falso ejecuta `remoto-recoge.sh` en local y se niega a ejecutar cualquier otra
  cosa. Se usó un equipo en `127.0.0.1` y otro en `192.0.2.x` (red de
  documentación). Resultado: secciones y `FIN`, permisos, estado incremental
  (`--since`), `omitido_reciente`, `no_arranca` → `omitido_wol`, y error si falta
  `FIN`.
- `apaga_si_libre`: sus tres ramas (`ESTABA_ENCENDIDO`, `OCUPADO`, `APAGANDO`), con
  un `systemctl` falso.
- `informe.py`: recalculado con LibreOffice headless, 0 errores de fórmula.
- Unidades: `systemd-analyze verify` sin errores; los calendarios dan 05:10 diario
  y domingo 04:30.

**Primera recogida real** (14/12, 09:49, en la VM): `ConfiguraMonitor.sh` sin
errores; 7 equipos leídos (SMRD-11, -18, IABD-00, -01, -04, -05, -14) y 33
apagados, en 12 s. Sacó a la luz el fallo de `gdm-password]` (ver «La recogida»).

**Sin probar todavía** (necesita la VM y los equipos):

- La recogida real como root: lectura del journal, `--output-fields` y
  `--list-boots -o json` en systemd 259. Si el JSON no viene, se usa `boots.txt`.
- `ConfiguraMonitor.sh` como root en controlubuntu.
- El aula **IABD** entera.
- Una pasada 05 real (WoL + apagado).

---

## [VERIFICAR] / preguntas abiertas (de la especificación)

1. ~~¿Dónde está el cron del apagado programado?~~ **Resuelto (14/12)**: en
   controlubuntu, en el crontab de **`AdmDistancia`**
   (`0 1,3,5,7,21,23 * * * bash …/ApagaEquiposSinConexion.sh`). El de root lo tiene
   comentado.
2. **IABD**: en la primera recogida (14/12), la clave de root de la VM entra en
   IABD-00, -01, -04, -05 y -14, y su journal trae `gnome-remote-desktop-daemon`,
   así que usan GNOME Remote Desktop como SMRD. **Falta saber** si IABD tiene apagado
   automático. Si lo tiene, poner sus horas en `MON_APAGADO_IABD`.
3. ¿Se sube el límite del journal en los equipos (drop-in de journald con
   `SystemMaxFiles=1000`)? Cambia los equipos de los alumnos: **requiere
   autorización expresa**. No está hecho.
4. ¿Copia de los informes fuera de la VM o envío por correo? No está hecho.
5. Profesores y cuentas locales **sí** aparecen en el informe, con su `categoria`
   (filtrable). Solo se quita `sistema`.
6. Plazo de conservación: 455 días por defecto (`MON_DIAS_CONSERVACION`).

## Convenciones

- Bash con `set -u`, sin preguntas (headless) y stdin a `/dev/null`. Ayuda con
  `-h | --help | -? | --ayuda`.
- Todo cambio de reglas de `procesa.py` se valida contra el histórico del 12/12
  (deben seguir saliendo 207 conexiones) antes de subirlo.
- Los `.sh` y `.py` llevan bit de ejecución, pero los timers los lanzan con
  `/bin/bash` explícito.
