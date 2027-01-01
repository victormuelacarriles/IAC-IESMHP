# CLAUDE.md — `utilesUbuntuControl/controlWeb/`

Web para encender y apagar los equipos del aula, en la VM controlubuntu. Sustituirá a `ssh alumno@<VM>`
([`homeAlumno/`](../homeAlumno/CLAUDE.md)). **Estado (2027-01-01)**: se entra con el usuario
real del dominio (Kerberos), y enciende de verdad los **40 equipos** de
SMRD e IABD (`CW_EQUIPOS_REALES=todos`; con una lista, los demás se simulan). Los profesores ven además quién hay
en cada equipo, abren su ficha, pueden apagarlo (**ya usado en real**) o reiniciarlo, y borrar perfiles que no sean de un profesor. De momento solo entra quien
esté en `CW_SOLO_USUARIOS`: el propietario y `smrv30`, con el que practica como alumno. Decisiones, motivos y fases siguientes: [`PLAN.md`](PLAN.md).

- **Dirección**: `https://10.0.32.252` y `https://10.0.72.252` (la misma web; cada uno usa la IP que
  alcanza). El navegador avisa del certificado: es propio.
- **Con todo inventado**: `CW_USUARIOS=simulados` y `CW_EQUIPOS_REALES=` en `controlweb.env`; las cuentas de prueba salen en la entrada.

## Ponerla en marcha

```bash
bash publica-dev.sh      # copia a /opt/controlWeb-dev de la VM y reconstruye los contenedores
```

Es la vía de desarrollo, desde el equipo del propietario y con su clave SSH. Al publicar se cierran las
sesiones abiertas. Ajustes en `controlweb.env`, comentados allí.

## Estructura

| Ruta | Qué es |
|---|---|
| `compose.yaml` | Contenedores `api`, `agente` y `web`, los tres en la red del host |
| `api/app/main.py` | Sesión del usuario |
| `api/app/comun.py` | Usuarios, equipos, sesiones y **permisos** (`equipos_de`: todo permiso pasa por ahí) |
| `api/app/tablero.py` | Estado de los equipos y reparto de cambios a los navegadores |
| `api/app/real.py` | Usuarios reales: `macs.csv`, `DATOS_USUARIOS` y contraseña por Kerberos (`kinit`) |
| `api/app/simulacion.py` | Personas inventadas (`Directorio`) y equipos simulados (`Simulados`) |
| `api/app/maquinas.py` | Equipos reales y reparto entre reales y simulados |
| `api/app/red.py` | Ping, puerto 3389 y WoL |
| `api/app/agente.py` | El contenedor `agente`: lo único que entra por SSH en los equipos. Tiene la clave |
| `api/app/equipo.py` | Lo que el agente ejecuta como root en el equipo, enviado por SSH: quién hay, ficha, apagar, reiniciar y borrar un perfil. Solo biblioteca estándar |
| `api/app/gente.py` | Habla con el agente y decide cuándo preguntar quién hay |
| `api/app/modulos/` | Una utilidad por fichero; de momento `encendido.py` |
| `web/src/modulos.ts` | Lista de utilidades; el menú aparece cuando hay más de una |
| `web/src/modulos/encendido/` | `MiEquipo` (alumno), `Cabecera` y `Aula` (profesor), `Ficha` y `CabeceraEquipo` (un equipo), `Carpetas` (las de un usuario), `Tabla` y `columnas.svelte.ts` (modo tabla), `Apagar` y `BorraPerfil` (confirmaciones), `Pantalla` |
| `web/Caddyfile` | HTTPS, cabeceras de seguridad y paso a la API |

**Añadir una utilidad**: un fichero en `api/app/modulos/` (incluido en `main.py`) y una entrada en
`web/src/modulos.ts`.

## Usuarios reales

- Salen de `/opt/IAC-IESMHP` de la VM (la rama que tenga clonada), no de `/opt/controlWeb-dev`. Tras un `git pull`
  se aplican solos en 1 min; si un fichero está mal, sigue con los datos anteriores y lo dice en el registro.
- Un profesor maneja las aulas donde tiene equipo en `DATOS_USUARIOS`.
- Al AD solo se le pregunta por usuarios de la lista. 4 fallos en 15 min cortan los intentos de ese usuario **en la
  web**, para no llegar al bloqueo del dominio. Una caída del AD no cuenta como fallo.
- Hay también un límite por IP, alto a propósito: muchos llegan con la del router (`10.0.32.254`).
- Si Kerberos falla, no se entra: no hay paso a LDAP sin cifrar. El motivo exacto queda en el registro.
- En `krb5.conf` (lo crea `real.py`) no poner `primary_kdc`: cada fallo contaría doble en el AD.

## Equipos reales

- Cada 5 s, un ping a todos los reales a la vez. Con 3 seguidos sin respuesta, `apagado`.
- El 3389 solo se mira mientras está `encendido` y aún no `listo`: cada 5 s los 3 primeros minutos y luego cada
  minuto. Cada conexión deja rastro en el equipo, y el Monitor lee esos registros. El 22 no se sondea (ver `PLAN.md`).
- Encender = WoL a la difusión del aula; si no responde, se repite una vez a los 60 s. A los 5 min, `fallo`.
- **Encendidos fallidos**: la tarjeta dice cuándo fue el último intento y cuántos van seguidos. Se guardan en
  `/estado/fallidos.json` (volumen `estado`), así que sobreviven a reiniciar o publicar la web. Se borran cuando el equipo responde.
- Los cambios de estado quedan en el registro con lo que han tardado (`EQUIPO IABD-05: arrancando -> encendido`).

## Quién hay y apagar (solo profesores, en sus aulas)

- **Abreviados**: nombre e iniciales de los apellidos («Ana OR»), sin contar «de», «del», «la»… (`Persona.corto`). El nombre
  completo no sale del servidor: no enviar nunca `Persona.nombre`.
- **Nombres**: negrita y subrayado, conectado; gris y cursiva, no conectado; rojo, tiene perfil en `/home` o sesión pero no
  está asignado a ese equipo. Siempre con su usuario entre paréntesis (si no está en `DATOS_USUARIOS`, solo el usuario).
- **Conectado** = sentado delante, por RDP con la conexión viva, o por SSH. Una sesión que nadie usa ahora sale en gris,
  pero **sí** se avisa de ella antes de apagar.
- No se enseña el perfil de `CW_CUENTAS_LOCALES`: está en todos los equipos. Si tienen sesión abierta, sí salen.
- `root` y los usuarios que contengan «admin» no cuentan para nada: ni salen en las tarjetas ni impiden o avisan al apagar
  (`de_administracion`, en `equipo.py`). ⚠ Un Ansible o un mantenimiento como root se corta sin aviso.
- **Cuándo se pregunta**: cada 30 s y solo mientras un profesor tenga la página abierta. La conexión se reutiliza y se
  cierra sola a los 60 s: el equipo apunta una entrada de root, no una cada vez.
- ⚠ Con la página abierta a las 05:10, el Monitor no apagaría los IABD: `apaga_si_libre` solo ignora la `10.0.32.252`, y
  a IABD se entra desde la `10.0.72.252`.
- **Apagar**: el profesor confirma viendo quién tiene sesión. El agente lo vuelve a mirar en el propio equipo y, si hay
  alguien que no salía en la lista, no apaga y se vuelve a preguntar. Queda en el registro quién apaga qué y a quién
  (`APAGAR`).
- Si un programa lo impide (bloqueo de systemd, p. ej. VMware con máquinas abiertas), se dice cuál y se puede seguir «de todas
  formas» (`systemctl … -i`). Con una **actualización en marcha** no se apaga ni forzando: dejaría los paquetes a medias. Se
  sabe por el cerrojo de dpkg.
- Estado `apagando` hasta 3 pings sin respuesta. Si a los 5 min sigue respondiendo, vuelve a `encendido` (IABD-06 tardó 174 s).
- **Reiniciar** (desde la ficha): las mismas comprobaciones. `reiniciando` hasta que deja de responder y vuelve; a los 10 min, `fallo`.
- **La clave** es la de root de la VM (`/root/.ssh/id_ed25519`), la misma del Monitor y el apagado por cron. Solo la ve el
  contenedor `agente`, que no escucha en la red: atiende a `api` por un socket y solo entiende `consulta`, `ficha`, `carpetas`,
  `apaga`, `reinicia` y `borra`, sobre equipos de `macs.csv`.
- «No se sabe quién hay: no deja entrar a la web»: falta la clave en ese equipo (le pasaba a IABD-13 en diciembre). Se
  reintenta a los 10 min.
- «Ha cambiado su clave SSH»: equipo reinstalado. `docker restart controlweb-agente-1`, que olvida las claves de host.

## Ficha del equipo (profesores, en sus aulas; alumnos, el suyo)

- Ocupa la página en lugar del mosaico (el propietario no quiere ventanas emergentes para esto), al 95 % del ancho. El nombre, el
  estado y los botones van en la franja superior; ahí no sale «Encender el aula». Cada equipo tiene su dirección,
  `…/#IABD-14`: valen Atrás, recargar y guardar el enlace (`eleccion.svelte.ts`).
- Se abre pulsando la tarjeta de un equipo encendido; para elegirlo, la casilla de la esquina. Columnas: memoria,
  procesador y gráficas; lo que más memoria usa; discos; y las personas. Los avisos, abajo del todo (así los quiere el propietario).
- **El alumno** la ve bajo su equipo cuando está encendido, sin botones de apagar ni reiniciar. El servidor la recorta antes de
  enviarla (`solo_de`, en `gente.py`): de los demás solo le llega cuántos tienen la sesión abierta y, sumado, lo que gastan sus
  programas («De otros usuarios»). Solo puede pedir sus propias carpetas.
- **Personas sin sesión**: «sin sesión abierta», si es su equipo; «no es su equipo, pero tiene archivos en él», en rojo, si no.
- Se le pregunta al equipo mientras está abierta: cada 5 s (10 s para un alumno) lo que cambia deprisa; cada 30 s, también discos, programas y avisos.
  Con la pestaña oculta, no. Si varios preguntan lo mismo a la vez, al equipo le llega una sola pregunta. No se guarda nada, y en los equipos no se instala nada.
- Lo que no se puede averiguar no sale. De los programas solo se ve el nombre, nunca sus argumentos (documentos, páginas).
- **Memoria y ZFS**: el ARC es RAM que ZFS usa de caché y devuelve si hace falta. Linux no lo cuenta como disponible; la ficha,
  sí. El aviso de poca memoria se basa en eso.
- **Carpetas de un usuario**: al pulsar una persona se abre a la derecha lo que ocupa cada carpeta suya, hasta tres niveles. Solo
  nombres de carpetas, nunca de archivos. Las pequeñas van juntas (`NIVELES`, en `equipo.py`). Es un `du` con la mínima prioridad, solo
  al pedirlo y con tope de 50 s. En el registro queda quién mira las de quién (`CARPETAS`).
- **Archivo más reciente**: bajo el total, su fecha y los días que lleva sin usarse; también en la ventana de borrar. Nunca se dice qué archivo es. No cuentan
  las carpetas donde escriben servicios sin que entre nadie (`SIN_USARLO`, en `equipo.py`: Docker, systemd) ni las fechas futuras.
  Si un perfil sin uso saliera como «usado hoy», buscar qué más escribe en él y añadirlo ahí.
- El uso de memoria de un programa es el PSS (lo compartido, repartido): sumar RSS inflaría los navegadores.

## Modo tabla (solo profesores)

- Interruptor que sale al filtrar por «Encendidos»; apagado al entrar. Las columnas se eligen con «Columnas» (se recuerdan en ese navegador), se
  ordenan pulsando el título y se filtran debajo. En las que llevan barra, el filtro admite «> 80» y «< 20» (por ciento); en las de espacio libre, «< 50» (GB).
- **Añadir una columna**: una entrada en `COLUMNAS` (`columnas.svelte.ts`). Los datos son los de la ficha.
- Con la tabla a la vista se pregunta la ficha a **todos los encendidos del aula**, 5 a la vez: cada 30 s lo que cambia deprisa; cada 5 min, también discos y
  avisos. Con un equipo abierto o la pestaña oculta, no. Si uno no contesta, pone «sin datos» y se reintenta cada vez más tarde (hasta 10 min).
- «Elegir todos» marca solo lo que pasa los filtros.
- Versiones de VMware, VirtualBox, VS Code y Flatpak: `instalado`, en `equipo.py`. Salen de dpkg (VS Code, también del snap), salvo VMware, que no
  es un paquete: `vmware --version`. De Flatpak, además, cuántas aplicaciones hay para todo el equipo; las que instale un usuario para sí no cuentan.

## Borrar un perfil (solo profesores, en sus aulas)

- Botón bajo las carpetas de la persona. Hay que escribir su usuario, y el servidor también lo comprueba. **No se puede deshacer.**
- **Nunca el de un profesor** de `DATOS_USUARIOS` ni el de `CW_CUENTAS_LOCALES`. Lo comprueban `encendido.py` y, por su cuenta, `agente.py`.
  A quien no está en la lista (`afr`, antiguos alumnos, `ubuntu`…) sí se le puede borrar, con un aviso: la web no sabe si es profesor.
- No hay forma de forzarlo. El equipo se niega si el usuario tiene sesión, una máquina virtual o un programa en marcha, si la carpeta no es suya
  o si hay **otra unidad conectada dentro** (se borraría lo de otro sitio, como el NAS). Los servicios que Docker deja
  en marcha sin sesión sí se paran.
- Primero cambia el nombre de la carpeta a `/home/.borrando-<usuario>-<hora>` y luego la borra un servicio (`iac-borra-perfil-…`), que
  sigue aunque se corte la conexión. Si el equipo se apaga a medias, la ficha avisa de los restos y se quitan en el siguiente borrado.
- Solo borra su carpeta de `/home`: ni su cuenta del dominio ni lo que tenga en `/datos`. En el registro, `BORRAR PERFIL`.
- `/home/ComparteProfesor` (IABD-00) es la carpeta compartida del aula, no una persona: está en `CW_CUENTAS_LOCALES`.

## A tener en cuenta

- Estados: `apagado` → `arrancando` → `encendido` (responde) → `listo` (escritorio remoto) → `apagando` o `reiniciando`, o `fallo`.
- Quién hay solo viaja al navegador de un profesor, y de sus aulas (`equipos_a_cargo`). A un alumno solo le llega
  lo suyo y el número de otras sesiones abiertas.
- Un solo proceso en `api`: sesiones, intentos y estados están en memoria. No subir el número de procesos.
- La política de contenido (CSP) solo admite ficheros propios: nada de estilos escritos en el HTML,
  ni letras o scripts de otros sitios.
- Caddy corre como root dentro de su contenedor, pero sin más permiso que abrir los puertos 80 y 443.
- El volumen `certificados` guarda la autoridad propia. Si se borra, todos vuelven a ver el aviso.
- `web/public/logo.png` es `ThinStation/imagenes/logoIESMHP.png` con el fondo transparente.

## Pruebas

```bash
cd api                                          # necesita fastapi y httpx
python -m unittest pruebas/prueba_api.py        # por separado: cada una con su configuración
python -m unittest pruebas/prueba_real.py
python -m unittest pruebas/prueba_maquinas.py
python -m unittest pruebas/prueba_agente.py
cd ../web && npm ci && npm run check
```

## Diagnóstico (en la VM)

```bash
docker compose -p controlweb ps
docker logs controlweb-api-1     # quién entra, qué enciende y qué apaga
docker logs controlweb-agente-1  # equipos en los que no se puede entrar
docker logs controlweb-web-1
```
