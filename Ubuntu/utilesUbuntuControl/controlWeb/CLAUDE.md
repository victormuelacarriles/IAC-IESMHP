# CLAUDE.md — `utilesUbuntuControl/controlWeb/`

Web para encender los equipos del aula, en la VM controlubuntu. Sustituirá a `ssh alumno@<VM>`
([`homeAlumno/`](../homeAlumno/CLAUDE.md)). **Estado (2027-01-01): solo simulación**, con personas y
equipos inventados; no envía nada a la red. Decisiones, motivos y fases siguientes: [`PLAN.md`](PLAN.md).

- **Dirección**: `https://10.0.32.252` y `https://10.0.72.252` (la misma web; cada uno usa la IP que
  alcanza). El navegador avisa del certificado: es propio.
- **Cuentas de prueba**: salen en la página de entrada.

## Ponerla en marcha

```bash
bash publica-dev.sh      # copia a /opt/controlWeb-dev de la VM y reconstruye los contenedores
```

Es la vía de desarrollo, desde el equipo del propietario y con su clave SSH. Al publicar se cierran las
sesiones abiertas. Ajustes en `controlweb.env` (modo e IP de entrada).

## Estructura

| Ruta | Qué es |
|---|---|
| `compose.yaml` | Contenedores `api` y `web`, los dos en la red del host |
| `api/app/main.py` | Sesión del usuario |
| `api/app/comun.py` | Centro, sesiones y **permisos** (`equipos_de`: todo permiso pasa por ahí) |
| `api/app/tablero.py` | Estado de los equipos y reparto de cambios a los navegadores |
| `api/app/simulacion.py` | Centro inventado. El real tendrá sus mismos métodos y se elegirá con `CW_MODO` |
| `api/app/modulos/` | Una utilidad por fichero; de momento `encendido.py` |
| `web/src/modulos.ts` | Lista de utilidades; el menú aparece cuando hay más de una |
| `web/src/modulos/encendido/` | Vista del alumno, mosaico del profesor y pantalla de un equipo |
| `web/Caddyfile` | HTTPS, cabeceras de seguridad y paso a la API |

**Añadir una utilidad**: un fichero en `api/app/modulos/` (incluido en `main.py`) y una entrada en
`web/src/modulos.ts`.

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
cd api && CW_MODO=simulacion python -m unittest pruebas/prueba_api.py    # necesita fastapi y httpx
cd web && npm ci && npm run check
```

## Diagnóstico (en la VM)

```bash
docker compose -p controlweb ps
docker logs controlweb-api-1     # quién entra y qué enciende
docker logs controlweb-web-1
```
