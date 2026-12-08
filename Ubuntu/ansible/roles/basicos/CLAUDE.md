# Rol `basicos`

## Qué hace
Reinstala/asegura el software base que el equipo *debería* traer ya desde el Live CD, pero que se vuelve a comprobar por si la ISO no lo dejó instalado:

- `python3`
- `python3-pip`
- `pipx`
- `ansible` (vía apt)
- `git`
- `curl` (lo usa, p. ej., el rol `nvidia` para descargar la clave/repo del
  NVIDIA Container Toolkit)

Además, **limpia `iac-gdm-noautologin.service`** (2026-12-08) en los equipos
instalados antes de esa fecha: borra los enlaces de habilitado
(`display-manager/gdm/gdm3.service.wants/`), la unidad y
`/usr/local/sbin/iac-gdm-noautologin.sh`. Ese servicio reescribía
`/etc/gdm3/custom.conf` en cada arranque y se eliminó del IaC (ver
`Ubuntu/RegistroDeCambios/20261208-Cambios.md`). Lo hace con `file: state=absent`,
**sin** `systemctl`/`daemon-reload` (desde Ansible se cuelgan en el primer
arranque; ver rol `rdp`). En equipos nuevos no hay nada que borrar.

## Estructura
- `tasks/main.yml` — siete tareas `apt`, todas con `state: present` y `update_cache: false` (la caché ya se refresca una vez en `pre_tasks` de `roles.yaml`), y la tarea de limpieza de `iac-gdm-noautologin`.
- Sin `defaults/`: no tiene variables.

## Notas
- Idempotente: si los paquetes ya están, no marca cambios.
- Es el primer rol de `roles.yaml`; el resto de roles asume que `python3`/`ansible` ya existen.
- No fija versiones: instala lo disponible en los repositorios configurados (proxy apt del aula).
