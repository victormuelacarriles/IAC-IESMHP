# CLAUDE.md — `utilesUbuntuControl/Supervision/`

El profesor ve las pantallas del aula **desde su Ubuntu instalado**, con su usuario normal y
su clave SSH de siempre (la de `Autorizados.txt`). No abre ningún puerto, y los alumnos no
lanzan nada. Es la extensión del sistema del modo RDP (`1e`/`1f`/`1g`), que sigue igual.

```bash
bash supervision.sh SMRD AOD     # aula y, opcional, módulo (dice quién falta)
bash supervision.sh --ayuda
```

| Fichero | Qué es |
|---------|--------|
| `supervision.sh` | Lanzador y ayuda. Carga `comun.sh` en el entorno. |
| `supervision.py` | Programa del profesor: busca equipos, entra, recoge, tabla en pantalla. |
| `captura-alumno.sh` | Agente que se **envía por SSH** al alumno en cada sesión. No se instala. |

Reutiliza, sin copiarlos, `1f-RecogeCapturas.py` (clase `Recolector`), `1f-Visor.html`,
`1e-ConvierteWebp.py` y `1e-CapturaPortal.py` de `ISO/26.04/`.

## Cómo funciona

- Cada 30 s busca SSH en la /24 del aula (salta NAS y proxys) y cada 10 s entra en los que
  responden. La conexión SSH se reutiliza: un inicio de sesión por equipo, no uno cada 10 s.
- **Live en modo RDP** (tiene `/run/iac-modordp`): ya captura él; solo se recoge.
- **Ubuntu instalado**, solo si está en el inventario del aula: arranca el servicio temporal
  `iac-supervision`. Avisa al alumno una vez por sesión y captura cada 5 s.
- Un equipo que no está en el inventario ni es un Live **no se toca**.
- Solo se captura a quien está **sentado delante** (sesión activa de `seat0`). Nunca a
  profesores (tipo `P` en `EnciendeAlumno.py`), sesiones por RDP, pantalla bloqueada ni consola.
- Entra como **root**. Si no puede, prueba las cuentas de los alumnos de ese equipo; en ese
  caso el alumno podría parar la captura (se vería el hueco) y el Monitor cuenta esa
  sesión SSH como suya.
- `NO ACCEDE`: la pantalla muestra la orden que el alumno pega para poner las claves.

Sin el rol Ansible [`supervision`](../../ansible/roles/supervision/CLAUDE.md), o hasta que el
alumno cierre sesión y vuelva a entrar una vez tras aplicarlo, captura con destello, cada 30 s.

## Dónde quedan las capturas

- **Profesor**: `Escritorio/Capturas/<aaaammdd-hhmm>-<AULA>[-<MÓDULO>]/`, con `index.html`. Se
  quedan hasta que las borre: calcula unos 2 GB por hora con 30 alumnos. Con menos de 500 MB
  libres deja de traer (no borra nada).
- **Alumno**: `/var/lib/iac-capturas` (solo root). Al cerrar se borra lo ya traído, salvo que
  haya otro profesor supervisando. Lo que no se recoja caduca a los 7 días.

**Cierre**: Ctrl+C, cerrar el terminal o cerrar la sesión. **Si el equipo se apaga de golpe**, los
alumnos siguen 10 min (`SUPERVISION_SIN_PROFESOR`); al relanzarlo antes de 1 h continúa en la
misma carpeta y trae lo que falta. Marca de sesión sin cerrar: `visor/en-curso`.

## Diagnóstico

- Profesor: `~/.local/state/IAC-IESMHP/supervision.log`
- Alumno: `journalctl -u iac-supervision` (solo cambios de estado)

## Pendiente

- **Windows 11** (profesor y alumno): otra tanda. Hoy sale como «Windows: todavía no».
