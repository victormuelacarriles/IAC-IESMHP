# PLAN — Web de control de aulas (`controlWeb/`)

Empezado el 2027-01-01. **Hecho: fase 1, con usuarios y equipos reales, y la fase 2 (apagar, reiniciar y ficha del equipo)**. Cómo está montada: `CLAUDE.md`.
Sustituye al acceso `ssh alumno@<VM>` (`homeAlumno/EnciendeAlumno.py`). Petición original: `quequiero.txt`.

## Requisitos acordados

- Entran alumnos y profesores con su usuario del dominio, desde el centro o desde casa por VPN
  (FortiClient). No se publica en internet.
- Una sola web en la VM controlubuntu, que atiende por sus dos IP. Cada uno usa la que alcanza:
  por VPN, `10.0.32.252`; desde el aula 72, `10.0.72.252`. No se enruta por el router central.
- En un contenedor Docker, con interfaz fluida y preparada para añadir más utilidades.
- De momento no hay nombre DNS ni certificado del centro.

## La VM (mirada el 2027-01-01, solo lectura)

| Dato | Valor | Consecuencia |
|---|---|---|
| Red | `ens3` 10.0.32.252/24, `ens4` 10.0.72.252/24; salida por 10.0.32.254 | El WoL sale directo a cada aula |
| `ip_forward` | 0 | Docker lo pondría a 1: hay que impedirlo |
| Puertos 80 y 443 | Libres. En uso: 22, 111, 3128 (apt-cacher-ng) | Sin conflictos |
| Recursos | 2 CPU, 3,3 GB de RAM | Basta para la web; justo para un Zabbix |
| Disco `/` | 27 GB, 17 GB libres (ampliado el 2027-01-01 con lo que quedaba en `ubuntu-vg`) | Suficiente; para más, agrandar antes `sda` en TrueNAS |
| Docker | Instalado el 2027-01-01: `docker.io` 29.1.3, `docker-compose-v2` 2.40.3 y `docker-buildx`, con `--no-install-recommends` (evita `ubuntu-fan`, que monta redes) | Solo hay redes `host` y `none` |
| Pruebas | `/opt/controlWeb-dev` (root, 0750). No usar `/opt/IAC-IESMHP`: `Reclona-IAC-IESMHP.sh` lo vacía | El original está en el repo |
| `EnciendeAlumno.py` | El de `/home/alumno` es igual que el del repo | La web lee el del repo |
| SSH de `alumno` | `ForceCommand` + `DisableForwarding yes` | Sin túneles: puede convivir con la web |

## Arquitectura

```
Navegador ──HTTPS──> web (Caddy): página compilada y cifrado
                       └─ 127.0.0.1 ──> api (Python + FastAPI, sin root)
                                          ├─ contraseña → Kerberos, AD 10.0.1.48 / 10.0.1.54
                                          ├─ estado     → ping y puerto 3389
                                          ├─ encender   → WoL a 10.0.32.255 / 10.0.72.255
                                          ├─ cambios en vivo → navegador (SSE)
                                          └─ socket ──> agente (con la clave SSH) → quién hay y apagar
```

| Parte | Elección | Por qué |
|---|---|---|
| Interfaz | Svelte + TypeScript + Vite | Animaciones y transiciones incluidas; páginas ligeras, también por VPN |
| Servidor | FastAPI (Python) | Vigila muchos equipos a la vez, envía cambios en vivo y reutiliza lo ya hecho en Python |
| Entrada HTTPS | Caddy | Crea y renueva su certificado; con DNS propio solo se cambia la configuración |
| Datos | `macs.csv` y `DATOS_USUARIOS` del repo | Siguen mandando los mismos ficheros |

Cada utilidad es un **módulo** con su parte de servidor y su parte de pantalla. El menú enseña a cada
uno los de su perfil. `encendido` es el primero e incluye el apagado; `red` será el siguiente.

### Detalles que no hay que olvidar

- **Red del host** (`network_mode: host`) en los contenedores. Con la red propia de Docker, el WoL no
  sale como broadcast a las aulas y se pierde la IP real del cliente.
- **Docker no debe convertir la VM en router** entre las VLAN 32 y 72. `daemon.json`: `ip-forward`,
  `iptables` e `ip6tables` a `false`, y `bridge: none` (ya puesto, escrito antes de instalar). El aviso
  «IPv4 forwarding is disabled» de `docker info` es lo que se busca. La imagen se construye con `network: host`.
- **Montar la carpeta `/opt/IAC-IESMHP`** en solo lectura, no los ficheros sueltos: `git pull` los
  sustituye y el contenedor seguiría viendo los antiguos.
- **Estado por ping y 3389, no sondeando el 22**: el sshd penaliza a la IP que conecta sin identificarse, y
  desde esta misma IP entran el Monitor y el apagado programado.
- Leer `DATOS_USUARIOS` sin ejecutar el fichero (`ast`).
- El servidor comprueba los equipos una vez para todos, no una vez por navegador abierto.
- Contenedores sin root, en solo lectura y con arranque automático, sin preguntas ni monitor.

## Seguridad

- HTTPS siempre. La contraseña no se guarda ni va al log. Se rechaza la contraseña vacía.
- Límite de intentos por usuario y por IP, por debajo del bloqueo del AD (25 fallos en 30 min, visto el
  2027-01-01).
- Cookie de sesión `HttpOnly`, `Secure`, `SameSite=Strict`, con caducidad. Permisos en el servidor.
- Con el AD, **Kerberos**: la contraseña no viaja por la red. El 88 responde en los dos DC. LDAPS (636)
  no sirve: cortan la conexión (`errno=104`), seguramente por no tener certificado. Si Kerberos falla, la web da
  error; nunca pasa a LDAP sin cifrar. **[VERIFICAR]** con un inicio de sesión real.
- Registro de quién enciende o apaga qué, cuándo y desde qué IP.
- **Certificado**: de momento, autoridad propia de Caddy, válida para las dos IP. Se puede instalar en
  los equipos del aula con un rol Ansible; en casa saldrá el aviso del navegador. Cuando haya DNS, el
  nombre tendrá que dar una IP u otra según la red de quien pregunte.

## Fases

### Fase 1 — Encender
1. ✔ Web en simulación, publicada en la VM (`10.0.32.252`), donde se depura por decisión del propietario.
2. ✔ Usuarios reales: Kerberos, `macs.csv` y `DATOS_USUARIOS`. Probado con el AD real.
   ✔ Equipos reales: los 40. IABD-05 tardó 35 s en estar listo.
   **Falta abrirla a los demás**: hoy solo entra el propietario (`CW_SOLO_USUARIOS`).
3. `ConfiguraWeb.sh`: Docker, ajustes y arranque desde `/opt/IAC-IESMHP`.
4. Convivencia con el SSH unas semanas; después, retirar el usuario `alumno`.

- Alumno: su equipo, botón Encender y estado en vivo (apagado, arrancando, encendido, listo para RDP).
- Profesor: además, mosaico de sus aulas; enciende uno, varios o el aula. «Aula» son los equipos con
  usuario asignado, como hoy; el resto se enciende a mano.

### Fase 2 — Apagar (solo profesores)
- ✔ Entra como root por SSH desde un **contenedor aparte** (`agente`), que solo sabe consultar sesiones y apagar. La
  web nunca ve la clave. Usa la que ya tenía la VM: una propia habría que repartirla antes por los 40 equipos.
- ✔ Enseña quién hay en cada equipo y pide confirmación si alguien tiene sesión. Detalle en `CLAUDE.md`.
- ✔ Probado en real el 2027-01-01: IABD-00 dejó de responder 40 s después de la orden.
- Hoy un profesor puede apagar, tras confirmarlo, un equipo en uso, también el de otro profesor de su aula. Decidir si
  se limita antes de dar de alta a más profesores.

- ✔ Reiniciar, forzar el apagado si lo impide un programa y ficha detallada del equipo.
- ✔ Borrar un perfil (nunca de un profesor), escribiendo su usuario. Usado en real el 2027-01-01 (SMRD-00 e IABD-16).

### Fase 3 — Monitor de la red (apuntado, para más adelante)
- Un pequeño Zabbix para profesores: qué responde y qué no, latencia, histórico y avisos.
- Decidir: qué se vigila (equipos, NAS, proxys, AD, routers, switches por SNMP), cuánto histórico se
  guarda y por dónde se avisa.
- Idea de partida: módulo `red` con un recolector aparte y SQLite. Un Zabbix completo iría justo en
  esta VM: habría que ampliarla o ponerlo en otra.

## Aparte

- Los nombres de los alumnos están en el repositorio, que es público. Sacarlos afecta al modo RDP, al
  Monitor y a Supervisión.
