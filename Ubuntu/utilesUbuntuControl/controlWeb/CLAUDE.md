# CLAUDE.md — `utilesUbuntuControl/controlWeb/`

Web para encender los equipos del aula, en la VM controlubuntu. Sustituirá a `ssh alumno@<VM>`
([`homeAlumno/`](../homeAlumno/CLAUDE.md)). **Estado (2027-01-01)**: se entra con el usuario
real del dominio (Kerberos), pero los **equipos son simulados**: no enciende nada. De momento solo entra quien
esté en `CW_SOLO_USUARIOS`. Decisiones, motivos y fases siguientes: [`PLAN.md`](PLAN.md).

- **Dirección**: `https://10.0.32.252` y `https://10.0.72.252` (la misma web; cada uno usa la IP que
  alcanza). El navegador avisa del certificado: es propio.
- **Con todo inventado**: `CW_USUARIOS=simulados` en `controlweb.env`; las cuentas de prueba salen en la entrada.

## Ponerla en marcha

```bash
bash publica-dev.sh      # copia a /opt/controlWeb-dev de la VM y reconstruye los contenedores
```

Es la vía de desarrollo, desde el equipo del propietario y con su clave SSH. Al publicar se cierran las
sesiones abiertas. Ajustes en `controlweb.env`, comentados allí.

## Estructura

| Ruta | Qué es |
|---|---|
| `compose.yaml` | Contenedores `api` y `web`, los dos en la red del host |
| `api/app/main.py` | Sesión del usuario |
| `api/app/comun.py` | Usuarios, equipos, sesiones y **permisos** (`equipos_de`: todo permiso pasa por ahí) |
| `api/app/tablero.py` | Estado de los equipos y reparto de cambios a los navegadores |
| `api/app/real.py` | Usuarios reales: `macs.csv`, `DATOS_USUARIOS` y contraseña por Kerberos (`kinit`) |
| `api/app/simulacion.py` | Personas inventadas (`Directorio`) y equipos simulados (`Equipos`). Los equipos reales tendrán los mismos métodos |
| `api/app/modulos/` | Una utilidad por fichero; de momento `encendido.py` |
| `web/src/modulos.ts` | Lista de utilidades; el menú aparece cuando hay más de una |
| `web/src/modulos/encendido/` | Vista del alumno, mosaico del profesor y pantalla de un equipo |
| `web/Caddyfile` | HTTPS, cabeceras de seguridad y paso a la API |

**Añadir una utilidad**: un fichero en `api/app/modulos/` (incluido en `main.py`) y una entrada en
`web/src/modulos.ts`.

## Usuarios reales

- Salen de `/opt/IAC-IESMHP` de la VM (la rama que tenga clonada), no de `/opt/controlWeb-dev`. Tras un `git pull`
  se aplican solos en 1 min; si un fichero está mal, sigue con los datos anteriores y lo dice en el registro.
- Un profesor maneja las aulas donde tiene equipo en `DATOS_USUARIOS`.
- Al AD solo se le pregunta por usuarios de la lista. 4 fallos en 15 min cortan los intentos de ese usuario **en la
  web**, para no llegar al bloqueo del dominio. Una caída del AD no cuenta como fallo.
- Si Kerberos falla, no se entra: no hay paso a LDAP sin cifrar. El motivo exacto queda en el registro.
- En `krb5.conf` (lo crea `real.py`) no poner `primary_kdc`: cada fallo contaría doble en el AD.

## A tener en cuenta

- Estados: `apagado` → `arrancando` → `encendido` (responde) → `listo` (escritorio remoto), o `fallo`.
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
cd ../web && npm ci && npm run check
```

## Diagnóstico (en la VM)

```bash
docker compose -p controlweb ps
docker logs controlweb-api-1     # quién entra y qué enciende
docker logs controlweb-web-1
```
