# CLAUDE.md — `utilesUbuntuControl/Supervision/`

El profesor ve las pantallas del aula **desde su Ubuntu instalado**, con su usuario normal y
su clave SSH de siempre (la de `Autorizados.txt`). No abre ningún puerto a la red (el visor, solo
en `127.0.0.1`), y los alumnos no lanzan nada. Es la extensión del sistema del modo RDP (`1e`/`1f`/`1g`), que sigue igual.

```bash
bash supervision.sh SMRD AOD     # aula y, opcional, módulo (dice quién falta)
bash supervision.sh --ayuda
```

| Fichero | Qué es |
|---------|--------|
| `supervision.sh` | Lanzador y ayuda. Carga `comun.sh` en el entorno. |
| `supervision.py` | Programa del profesor: busca equipos, entra, recoge, tabla en pantalla. |
| `captura-alumno.sh` | Agente que se **envía por SSH** al alumno en cada sesión. No se instala. |
| `mensaje-alumno.py` | Muestra un mensaje en la pantalla del alumno. También se envía cada vez. |

Reutiliza, sin copiarlos, `1f-RecogeCapturas.py` (clase `Recolector`), `1f-Visor.html`,
`1e-ConvierteWebp.py` y `1e-CapturaPortal.py` de `ISO/26.04/`.

## Cómo funciona

- Cada 30 s busca SSH en la /24 del aula (salta NAS y proxys) y cada 10 s entra en los que
  responden. La conexión SSH se reutiliza: un inicio de sesión por equipo, no uno cada 10 s.
- **Live en modo RDP** (tiene `/run/iac-modordp`): ya captura él; solo se recoge.
- **Ubuntu instalado**, solo si está en el inventario del aula: arranca el servicio temporal
  `iac-supervision`. Avisa al alumno una vez por sesión y captura cada 5 s. El equipo del
  profesor se trata como los demás.
- Un equipo que no está en el inventario ni es un Live **no se toca**.
- Se captura a **todos los alumnos con escritorio abierto** en el equipo: el sentado (sesión
  activa de `seat0`) y los conectados por RDP, que salen como `IABD-16 (RDP)`. Cada uno tiene su
  proceso en el agente. Nunca a profesores (tipo `P` en `EnciendeAlumno.py`) ni, en su propio
  equipo, a quien lanza la supervisión; tampoco pantallas bloqueadas, consola ni sesiones SSH.
- La sesión RDP que un alumno abre **desde un Live en modo RDP no se captura**: ya se ve en la
  pantalla del Live. Sale en «Ya se ven en su modo RDP». Se sabe por la IP de origen (la conexión al
  3389 o, si no la hay, `RemoteHost` de `loginctl`), no por el usuario: si abre su sesión desde otro
  sitio, sí se captura. Si el Live deja de mandar capturas 60 s, también. Solo con Live de la red
  del aula que se supervisa. Lo que se capturara antes de conocer el Live solo se ve en la copia final.
- Entra como **root**. Si no puede, prueba las cuentas de los alumnos de ese equipo; en ese
  caso el alumno podría parar la captura (se vería el hueco), el Monitor cuenta esa
  sesión SSH como suya y, si hay varios alumnos en el equipo, solo se captura a uno.
- `NO ACCEDE`: la pantalla muestra la orden que el alumno pega para poner las claves.

## Capturas repetidas

La pantalla se mira cada 5 s, pero solo se guarda si cambia (`1e-ConvierteWebp.py`; igual en el Live):
al momento si el cambio es de verdad, **una por minuto** si es diminuto (reloj, cursor: menos de unos
300 píxeles en 1920x1080) y ninguna si no cambia nada. Lo que se escribe poco a poco se acumula.

- Los ratos sin cambios se apuntan en `sin_cambios.txt`, junto a las capturas. Sirven de señal de vida:
  sin ellos el alumno saldría parado a los 40 s.
- Visor: «Sin cambios desde 13:20» en la tarjeta a partir de 1 min. En la línea de tiempo, franja alta = la
  pantalla cambia; línea fina = sin cambios; vacío = no hay capturas.
- Tras una pausa (bloqueo, otra sesión, 45 s sin mirar) siempre se guarda una.
- ⚠ El profesor tiene que tener el repo al día: con el visor antiguo, quien no haga nada sale parado.

Sin el rol Ansible [`supervision`](../../ansible/roles/supervision/CLAUDE.md), o hasta que el
alumno cierre sesión y vuelva a entrar una vez tras aplicarlo, captura con destello, cada 30 s.
Por RDP hay que **cerrar la sesión**: desconectar no basta, porque sigue abierta.

## Mensajes a los alumnos

Con el visor abierto en `http://127.0.0.1:9220/` (`SUPERVISION_PUERTO_VISOR`; si está ocupado, otro:
la dirección sale en pantalla), **✉ Mensaje** manda un texto de hasta 300 caracteres a los alumnos
marcados en la lista, o al que esté en grande. Cada tarjeta dice Enviado, Leído o No entregado.

- Va por SSH al momento, a Ubuntu instalado y a Live en modo RDP, como servicio `iac-mensaje-<id>`.
- Es un aviso **urgente** de GNOME, no una ventana: sale por encima de Remmina a pantalla completa y
  con «No molestar», y no se quita solo. GNOME junta las líneas en un párrafo y enseña unas 6.
- **Leído**: ha pulsado «Entendido» o el aviso, o lo ha cerrado. Llega en la visita siguiente (10 s).
- Con la pantalla bloqueada espera a que la desbloquee (4 h como mucho). Si ya tiene uno sin cerrar,
  el nuevo sale después. La tarjeta solo sigue el último mandado.
- El servidor solo atiende al usuario que supervisa (mira en `/proc/net/tcp` de quién es la conexión:
  puede haber alumnos por RDP en el mismo equipo) y rechaza lo que pidan otras páginas web.
- `index.html` abierto como fichero no tiene el botón. Tampoco el profesor en el Live (`1f`).

## Dónde quedan las capturas

- **Profesor**: `Escritorio/Capturas/<aaaammdd-hhmm>-<AULA>[-<MÓDULO>]/`, con `index.html`. Se
  quedan hasta que las borre: calcula como mucho unos 2 GB por hora con 30 alumnos (menos cuanto menos cambien las pantallas). Con menos de 500 MB
  libres deja de traer (no borra nada).
- **Alumno**: `/var/lib/iac-capturas` (solo root). Al cerrar se borra lo ya traído, salvo que
  haya otro profesor supervisando. Lo que no se recoja caduca a los 7 días.

**Cierre**: Ctrl+C, cerrar el terminal o cerrar la sesión. **Si el equipo se apaga de golpe**, los
alumnos siguen 10 min (`SUPERVISION_SIN_PROFESOR`); al relanzarlo antes de 1 h continúa en la
misma carpeta y trae lo que falta. Marca de sesión sin cerrar: `visor/en-curso`.

## Diagnóstico

- Profesor: `~/.local/state/IAC-IESMHP/supervision.log`
- Alumno: `journalctl -u iac-supervision` (solo cambios de estado); mensajes: `journalctl -u 'iac-mensaje-*'`

## Pendiente

- **Mensajes**: vistos en real en un Live (leído) y por RDP. Falta un Live con Remmina a pantalla
  completa y la pantalla bloqueada.
- **RDP desconectado sin cerrar sesión**: sin comprobar qué da GNOME (pantalla bloqueada, fallo o
  la última imagen). Si no da imagen, sale «NO SE CAPTURA: no da imagen».
- **Windows 11** (profesor y alumno): otra tanda. Hoy sale como «Windows: todavía no».
