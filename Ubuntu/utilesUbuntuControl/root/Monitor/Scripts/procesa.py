#!/usr/bin/env python3
"""procesa.py — De los datos en bruto (bruto/<EQUIPO>/<recogida>/) a los CSV normalizados.

Lee TODAS las recogidas de cada equipo (son incrementales y se solapan: se deduplica),
y escribe en $MON_DATOS/procesado/:

  sesiones.csv        una fila por sesión (rdp | ssh | local_grafico | local_texto)
  conexiones_rdp.csv  una fila por conexión del cliente RDP (tiempo realmente conectado)
  equipos.csv         cobertura de datos de cada equipo (desde/hasta, última lectura...)
  avisos.csv          equipos sin leer, huecos de journal, casos dudosos

Reglas (detalle en ../CLAUDE.md):
  - Journal manda. wtmp solo aporta sesiones que empiezan fuera de cualquier arranque
    que conozca el journal (antes de que empezara, o en huecos).
  - Clave de sesión = (_BOOT_ID, PID): los PID se reutilizan entre arranques.
  - Sesión sin cierre: fin de su arranque (apagado) o, si es el arranque que estaba en
    marcha en la última recogida, hora de esa recogida (sigue_abierta).

Uso: source comun-monitor.sh && python3 procesa.py
"""
import csv
import gzip
import json
import re
import struct
import sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path

import moncomun as mc

UTC = timezone.utc
CINCO_S = timedelta(seconds=5)

# ----------------------------------------------------------------------------
# Lectura de una recogida
# ----------------------------------------------------------------------------
LINEA_BOOT = re.compile(r'^\s*(-?\d+)\s+([0-9a-f]{32})\s+\S+\s+(\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d) (\S+)'
                        r'\s+\S+\s+(\d{4}-\d\d-\d\d) (\d\d:\d\d:\d\d) (\S+)')


def _fecha_tz(fecha, hora, tz):
    dt = datetime.fromisoformat(f'{fecha} {hora}')
    return dt.replace(tzinfo=UTC) if tz.upper() in ('UTC', 'GMT', 'Z') else dt.replace(tzinfo=mc.ZONA)


def leer_boots(carpeta):
    """{boot_id: (primera, ultima)} de boots.json (systemd >= 251) o boots.txt."""
    out = {}
    fj = carpeta / 'boots.json'
    if fj.is_file() and fj.stat().st_size > 2:
        try:
            for b in json.loads(fj.read_text(errors='replace')):
                bid = (b.get('boot_id') or '').replace('-', '')
                a, z = b.get('first_entry'), b.get('last_entry')
                if bid and a and z:
                    out[bid] = (datetime.fromtimestamp(int(a) / 1e6, UTC), datetime.fromtimestamp(int(z) / 1e6, UTC))
            if out:
                return out
        except (ValueError, TypeError):
            out = {}
    ft = carpeta / 'boots.txt'
    if ft.is_file():
        for linea in ft.read_text(errors='replace').splitlines():
            m = LINEA_BOOT.match(linea)
            if m:
                out[m[2]] = (_fecha_tz(m[3], m[4], m[5]), _fecha_tz(m[6], m[7], m[8]))
    return out


def leer_journal(carpeta):
    """Eventos (rt_us, boot, ident, pid, msg) del journal.json.gz de una recogida."""
    f = carpeta / 'journal.json.gz'
    if not f.is_file():
        return
    with gzip.open(f, 'rt', encoding='utf-8', errors='replace') as fh:
        for linea in fh:
            try:
                j = json.loads(linea)
                rt = int(j['__REALTIME_TIMESTAMP'])
            except (ValueError, KeyError, TypeError):
                continue
            msg = j.get('MESSAGE')
            if isinstance(msg, list):            # mensajes no UTF-8 vienen como lista de bytes
                msg = bytes(x for x in msg if isinstance(x, int)).decode('utf-8', 'replace')
            # PAM de GDM usa el identificador "gdm-password]" (con corchete): se normaliza
            ident = (j.get('SYSLOG_IDENTIFIER') or j.get('_COMM') or '').rstrip(']')
            try:
                pid = int(j.get('SYSLOG_PID') or j.get('_PID') or 0)
            except ValueError:
                pid = 0
            yield rt, (j.get('_BOOT_ID') or '').replace('-', ''), ident, pid, msg or ''


WTMP_FMT = 'hi32s4s32s256shhiii4i20s'     # struct utmp de glibc x86_64: 384 bytes
WTMP_SZ = struct.calcsize(WTMP_FMT)


def _txt(b):
    return b.split(b'\0')[0].decode(errors='replace')


def leer_wtmp(carpeta):
    f = carpeta / 'wtmp.gz'
    if not f.is_file():
        return []
    try:
        data = gzip.open(f).read()
    except (OSError, EOFError):
        return []
    out = []
    for i in range(0, len(data) - WTMP_SZ + 1, WTMP_SZ):
        tipo, pid, line, _id, user, host, _e1, _e2, _ses, sec, usec, *_ = struct.unpack(WTMP_FMT, data[i:i + WTMP_SZ])
        out.append((sec, usec, tipo, pid, _txt(line), _txt(user), _txt(host)))
    return out


# ----------------------------------------------------------------------------
# Datos de un equipo: une todas sus recogidas
# ----------------------------------------------------------------------------
class Equipo:
    def __init__(self, nombre, carpeta):
        self.nombre = nombre
        self.recogidas = []      # [(meta, carpeta)] en orden cronológico
        self.eventos = []        # [(t, boot, ident, pid, msg)] ordenados
        self.boots = {}          # boot_id -> [primera, ultima]
        self.boots_reales = {}   # los mismos, solo de recogidas reales (no importa-historico)
        self.wtmp = []           # registros únicos, en orden
        self.ahora = None        # hora (remota) de la última recogida
        self.actual = None       # arranque en marcha en la última recogida
        self.huecos = []         # (desde, hasta) sin journal entre recogidas
        if not carpeta.is_dir():
            return
        vistos, wvistos = set(), set()
        ev, ev_hist = [], []     # lo importado con importa-historico.py va aparte
        anterior = None
        for d in sorted(p for p in carpeta.iterdir() if (p / 'meta.txt').is_file()):
            meta = mc.leer_meta(d / 'meta.txt')
            try:
                ahora = mc.desde_epoch(meta['epoch_remoto'])
            except (KeyError, ValueError):
                continue
            self.recogidas.append((meta, d))
            bts = leer_boots(d)
            hist = meta.get('pasada') == 'historico'
            for dic in (self.boots,) if hist else (self.boots, self.boots_reales):
                for bid, (a, z) in bts.items():
                    if bid in dic:
                        dic[bid] = [min(dic[bid][0], a), max(dic[bid][1], z)]
                    else:
                        dic[bid] = [a, z]
            # hueco: lo más antiguo que conserva este journal es posterior a la recogida anterior
            if anterior is not None and bts:
                primero = min(a for a, _ in bts.values())
                if primero > anterior + timedelta(minutes=5):
                    self.huecos.append((anterior, primero))
            anterior = ahora
            destino = ev_hist if hist else ev
            for rt, boot, ident, pid, msg in leer_journal(d):
                clave = (boot, rt, ident, pid, msg)
                if clave in vistos:
                    continue
                vistos.add(clave)
                destino.append((rt, boot, ident, pid, msg))
            for r in leer_wtmp(d):
                if r not in wvistos:
                    wvistos.add(r)
                    self.wtmp.append(r)
            if self.ahora is None or ahora >= self.ahora:
                self.ahora, self.actual = ahora, meta.get('boot_id', '').replace('-', '')
        # Lo histórico (marcas de µs sintéticas, no deduplica con el journal real) solo
        # cuenta para lo anterior al primer evento recogido de verdad.
        corte = min((e[0] for e in ev), default=None)
        ev += [e for e in ev_hist if corte is None or e[0] < corte]
        ev.sort(key=lambda e: e[0])          # estable: con el mismo instante, orden de lectura
        self.eventos = [(datetime.fromtimestamp(rt / 1e6, UTC), b, i, p, m) for rt, b, i, p, m in ev]
        self.wtmp.sort(key=lambda r: (r[0], r[1]))

    def fin_arranque(self, boot, t):
        """Hasta cuándo pudo durar algo que empezó en t dentro del arranque boot."""
        if boot and boot == self.actual:
            return self.ahora
        if boot in self.boots:
            return self.boots[boot][1]
        return t

    def en_journal(self, t, tipo):
        """¿Cubre el journal una sesión de este tipo que empieza en t? Lo importado con
        importa-historico.py solo traía líneas de GDM/RDP: no cubre SSH ni consola."""
        dentro = lambda bs: any(a <= t <= z + CINCO_S for a, z in bs.values())
        if dentro(self.boots_reales):
            return True
        return tipo in ('rdp', 'local_grafico') and dentro(self.boots)


# ----------------------------------------------------------------------------
# RDP: conexiones del cliente (port de analiza_rdp_v2.py, clave = _BOOT_ID)
# ----------------------------------------------------------------------------
AUTH = re.compile(r'pam_sss\(gdm-password:auth\): authentication success;.*rhost=(\S*)\s+user=(\S+)')
OPEN_GDM = re.compile(r'pam_unix\(gdm-password:session\): session opened for user ([^(\s]+)')
CLOSE_GDM = re.compile(r'pam_unix\(gdm-password:session\): session closed for user (\S+)')
HANDOVER_MAX = timedelta(seconds=15)


def analiza_rdp(E):
    """Devuelve (conexiones, sesiones_gdm, casadas).

    Una conexión empieza con el "[RDP.RDPGFX] CapsAdvertise" del gnome-remote-desktop-daemon
    DE LA SESIÓN DEL USUARIO y acaba con "[RDP] Network or intentional disconnect", el cierre
    de la sesión o el apagado. Trampas resueltas: ver CLAUDE.md (greeter que se reinicia,
    PID reutilizados, reconexión a sesión previa al journal).
    """
    auth, ses, dueno, abiertas, conex = {}, {}, {}, {}, []
    recientes, auths_rdp, casadas = [], [], set()
    arranque = object()

    def cerrar(dp, t, motivo):
        ini, b0 = abiertas.pop(dp)
        u, g = dueno[dp]
        conex.append(dict(usuario=u, origen=ses[g]['rhost'], inicio=ini, fin=t, cierre=motivo,
                          arranque=b0, sesion=g))

    for t, boot, ident, pid, msg in E.eventos:
        if boot != arranque:     # nuevo arranque: cerrar lo abierto y olvidar PID
            for dp in list(abiertas):
                ini, b0 = abiertas[dp]
                cerrar(dp, E.fin_arranque(b0, ini), 'apagado')
            dueno.clear(); recientes.clear(); auths_rdp.clear()
            arranque = boot
        if ident == 'gdm-password':
            k = (boot, pid)
            if (m := AUTH.search(msg)):
                auth[k] = (m[1], mc.normaliza(m[2]))
                if m[1]:
                    auths_rdp.append((t, mc.normaliza(m[2]), m[1], k))
            elif (m := OPEN_GDM.search(msg)):
                rhost = auth.get(k, ('', ''))[0]
                ses[k] = dict(user=mc.normaliza(m[1]), rhost=rhost, ini=t, fin=None)
                if rhost:
                    recientes.append((t, k))
            elif (m := CLOSE_GDM.search(msg)) and k in ses:
                ses[k]['fin'] = t
                for dp, (u, gp) in list(dueno.items()):
                    if gp == k and dp in abiertas:
                        cerrar(dp, t, 'cierre_sesion')
        elif ident == 'gnome-remote-desktop-daemon':
            if 'RDPGFX] CapsAdvertise' in msg:
                if pid not in dueno:
                    usados = {gp for (_, gp) in dueno.values()}
                    cand = [g for (t0, g) in recientes if timedelta(0) <= t - t0 <= HANDOVER_MAX and g not in usados]
                    if cand:
                        g = cand[-1]
                    else:
                        # reconexión a una sesión abierta antes del inicio del journal: CapsAdvertise
                        # justo después de una autenticación RDP QUE NO ABRIÓ SESIÓN NUEVA (si la abrió,
                        # esto es el daemon del greeter que se reinicia y no cuenta)
                        ra = [a for a in auths_rdp if timedelta(0) <= t - a[0] <= HANDOVER_MAX and a[3] not in ses]
                        if not ra:
                            continue
                        ta, u, rh, ap = ra[-1]
                        g = ('previa',) + ap
                        ses[g] = dict(user=u, rhost=rh, ini=ta, fin=None)
                    dueno[pid] = (ses[g]['user'], g)
                    casadas.add(g)
                if pid not in abiertas and ses[dueno[pid][1]]['fin'] is None:
                    abiertas[pid] = (t, boot)
            elif '[RDP] Network or intentional disconnect' in msg and pid in abiertas:
                cerrar(pid, t, 'desconexion')
    for dp in list(abiertas):
        ini, b0 = abiertas[dp]
        fin = E.fin_arranque(b0, ini)
        cerrar(dp, fin, 'sigue_abierta' if fin == E.ahora else 'apagado')
    for c in conex:              # conexiones que cruzan un apagado: recortar al fin del arranque
        fb = E.fin_arranque(c['arranque'], c['inicio'])
        if c['fin'] > fb:
            c['fin'], c['cierre'] = fb, 'apagado'
    return conex, ses, casadas


# ----------------------------------------------------------------------------
# Sesiones de todos los tipos (journal): PAM session opened/closed
# ----------------------------------------------------------------------------
PAM_OPEN = re.compile(r'pam_unix\(([\w-]+):session\): session opened for user ([^(\s]+)')
PAM_CLOSE = re.compile(r'pam_unix\(([\w-]+):session\): session closed for user ([^(\s]+)')
ACCEPTED = re.compile(r'Accepted (\S+) for (\S+) from (\S+) port (\d+)')
SERVICIOS = {'gdm-password', 'gdm-autologin', 'sshd', 'login'}
USUARIOS_IGNORADOS = {'gdm', 'gdm-greeter', 'gnome-initial-setup', 'login', 'reboot', 'shutdown', 'runlevel'}


def ignorado(u):
    return not u or u in USUARIOS_IGNORADOS or u.startswith('gdm-greeter')


def analiza_sesiones(E, ses_gdm, casadas):
    abiertas, out = {}, []
    acc, acc_recientes = {}, []
    arranque = object()

    def cerrar(k, t, motivo):
        s = abiertas.pop(k)
        s['fin'], s['cierre'] = t, motivo
        out.append(s)

    for t, boot, ident, pid, msg in E.eventos:
        if boot != arranque:
            for k in list(abiertas):
                s = abiertas[k]
                fin = E.fin_arranque(s['arranque'], s['inicio'])
                cerrar(k, fin, 'sigue_abierta' if fin == E.ahora else 'apagado')
            acc.clear(); acc_recientes.clear()
            arranque = boot
        if ident in ('sshd', 'sshd-session') and (m := ACCEPTED.search(msg)):
            acc[(boot, pid)] = (mc.normaliza(m[2]), m[3])
            acc_recientes.append((t, mc.normaliza(m[2]), m[3]))
            continue
        if (m := PAM_OPEN.search(msg)) and m[1] in SERVICIOS:
            serv, u = m[1], mc.normaliza(m[2])
            if ignorado(u):
                continue
            origen, tipo, dudoso = '', '', ''
            if serv.startswith('gdm'):
                g = ses_gdm.get((boot, pid))
                origen = g['rhost'] if g else ''
                tipo = 'rdp' if (origen or (boot, pid) in casadas) else 'local_grafico'
                if tipo == 'rdp' and (boot, pid) not in casadas:
                    dudoso = 'sesión RDP sin conexión del cliente (no llegó a mostrar escritorio)'
            elif serv == 'sshd':
                tipo = 'ssh'
                a = acc.get((boot, pid))
                if not a:                       # otro PID: el Accepted más reciente del mismo usuario
                    cand = [x for x in acc_recientes if x[1] == u and timedelta(0) <= t - x[0] <= timedelta(seconds=30)]
                    a = cand[-1][1:] if cand else None
                origen = a[1] if a else ''
            else:
                tipo = 'local_texto'
            abiertas[(boot, pid, serv)] = dict(usuario=u, tipo=tipo, origen=origen, inicio=t, fin=None,
                                               cierre='', fuente='journal', arranque=boot, dudoso=dudoso)
        elif (m := PAM_CLOSE.search(msg)) and m[1] in SERVICIOS:
            k = (boot, pid, m[1])
            if k in abiertas:
                cerrar(k, t, 'cierre_sesion')
    for k in list(abiertas):
        s = abiertas[k]
        fin = E.fin_arranque(s['arranque'], s['inicio'])
        cerrar(k, fin, 'sigue_abierta' if fin == E.ahora else 'apagado')
    return out


# ----------------------------------------------------------------------------
# wtmp: sesiones de antes del journal (o de sus huecos)
# ----------------------------------------------------------------------------
MAX_SESION = timedelta(hours=18)


def siguiente_apagado(t, horas):
    c = mc.local(t).replace(minute=0, second=0, microsecond=0) + timedelta(hours=1)
    while c.hour not in horas:
        c += timedelta(hours=1)
    return c.replace(tzinfo=mc.ZONA).astimezone(UTC)


def tipo_wtmp(line):
    if line == 'headless':
        return 'rdp'
    if line.startswith('pts/'):
        return 'ssh'
    if line in ('tty1', 'tty2') or line.startswith(':'):
        return 'local_grafico'
    return 'local_texto'


def analiza_wtmp(E, aula):
    """Sesiones de wtmp que el journal no cubre. wtmp no registra arranques en esta imagen:
    un arranque nuevo se detecta porque el PID de los USER_PROCESS baja."""
    regs = E.wtmp
    horas = mc.horas_apagado(aula)
    sin_apagado = E.nombre in mc.sin_apagado()
    seg, n, ultimo_pid = [], 0, -1
    for r in regs:
        if r[2] == 7:
            if r[3] < ultimo_pid:
                n += 1
            ultimo_pid = r[3]
        seg.append(n)
    ultimo = seg[-1] if seg else -1
    fin_seg = {}
    for r, s in zip(regs, seg):
        t = datetime.fromtimestamp(r[0], UTC)
        fin_seg[s] = max(fin_seg.get(s, t), t)
    dead = defaultdict(list)
    for i, r in enumerate(regs):
        if r[2] == 8:
            dead[(r[3], r[4])].append(i)
    out = []
    for i, (sec, usec, tipo, pid, line, user, host) in enumerate(regs):
        u = mc.normaliza(user)
        if tipo != 7 or ignorado(u):
            continue
        t = datetime.fromtimestamp(sec, UTC)
        tp = tipo_wtmp(line)
        if E.en_journal(t, tp):
            continue                     # el journal manda
        fin, cierre, dudoso = None, '', ''
        for j in dead.get((pid, line), []):
            tj = datetime.fromtimestamp(regs[j][0], UTC)
            if j > i and seg[j] == seg[i] and tj - t <= MAX_SESION:
                fin, cierre = tj, 'cierre_sesion'
                break
        if fin is None:
            if seg[i] == ultimo and E.ahora and not E.boots:
                fin, cierre = E.ahora, 'sigue_abierta'
            elif tp == 'rdp' and horas and not sin_apagado:
                fin = siguiente_apagado(t, horas)
                if seg[i] != ultimo:     # si reinició antes (lo sabemos por wtmp), no pudo durar más
                    fin = min(fin, siguiente_apagado(fin_seg[seg[i]], horas))
                cierre = 'estimado'
            else:
                fin, cierre = t, 'desconocido'
                dudoso = 'sin cierre en wtmp: duración desconocida (cuenta 0 min)'
        if tp.startswith('local'):
            dudoso = (dudoso + '; ' if dudoso else '') + f'tipo local deducido del terminal ({line})'
        out.append(dict(usuario=u, tipo=tp, origen=host, inicio=t, fin=fin, cierre=cierre,
                        fuente='wtmp', arranque='', dudoso=dudoso))
    return out


def enriquece_con_wtmp(E, sesiones):
    """Una sesión gdm sin rhost en el journal es RDP si wtmp tiene un 'headless' del mismo
    usuario a la misma hora (y de ahí sale la IP de origen)."""
    headless = [(datetime.fromtimestamp(r[0], UTC), mc.normaliza(r[5]), r[6]) for r in E.wtmp
                if r[2] == 7 and r[4] == 'headless']
    for s in sesiones:
        if s['fuente'] == 'journal' and s['tipo'] in ('rdp', 'local_grafico') and not s['origen']:
            for t, u, h in headless:
                if u == s['usuario'] and abs((t - s['inicio']).total_seconds()) <= 10:
                    s['tipo'], s['origen'] = 'rdp', h
                    break


def marca_mismo_segundo(sesiones, conexiones):
    """Dos usuarios que abren sesión RDP en el mismo segundo y equipo: el reparto puede ir cruzado."""
    por_seg = defaultdict(set)
    for s in sesiones:
        if s['tipo'] == 'rdp' and s['fuente'] == 'journal':
            por_seg[s['inicio'].replace(microsecond=0)].add(s['usuario'])
    malos = {k for k, us in por_seg.items() if len(us) > 1}
    motivo = 'dos usuarios entran por RDP en el mismo segundo: el reparto puede estar cruzado'
    for x in list(sesiones) + list(conexiones):
        ini = x.get('ini_sesion', x['inicio'])
        if x.get('tipo', 'rdp') == 'rdp' and ini.replace(microsecond=0) in malos:
            x['dudoso'] = (x['dudoso'] + '; ' if x.get('dudoso') else '') + motivo
    return malos


# ----------------------------------------------------------------------------
# Principal
# ----------------------------------------------------------------------------
CAMPOS_SES = ['aula', 'equipo', 'usuario', 'nombre', 'categoria', 'tipo', 'origen', 'inicio', 'fin',
              'minutos', 'cierre', 'fuente', 'arranque', 'dudoso', 'motivo']
CAMPOS_EQ = ['aula', 'equipo', 'ip', 'recogidas_ok', 'primera_recogida', 'ultima_recogida',
             'journal_desde', 'journal_hasta', 'wtmp_desde', 'dias_sin_leer', 'ultimo_resultado',
             'ultimo_detalle', 'sesiones', 'conexiones_rdp', 'minutos_rdp', 'huecos']
CAMPOS_AV = ['aula', 'equipo', 'tipo', 'desde', 'hasta', 'detalle']


def fila(aula, eq, x, info, tipo=None):
    u = x['usuario']
    minutos = round((x['fin'] - x['inicio']).total_seconds() / 60, 2)
    d = x.get('dudoso', '')
    return dict(aula=aula, equipo=eq, usuario=u, nombre=info.get(u, {}).get('nombre', ''),
                categoria=mc.categoria(u, x['origen'], info), tipo=tipo or x['tipo'], origen=x['origen'],
                inicio=mc.texto(x['inicio']), fin=mc.texto(x['fin']), minutos=minutos, cierre=x['cierre'],
                fuente=x.get('fuente', 'journal'), arranque=x.get('arranque', ''),
                dudoso='s' if d else 'n', motivo=d)


def marca_rafagas(filas, ips_admin=frozenset()):
    """SSH automatizado (p. ej. Ansible de rolesUsuario entrando como cada alumno, una conexión
    por tarea). No es uso real: pasa a 'sistema'. Dos reglas (mismo equipo y mismo origen):
      a) 2 o más usuarios DISTINTOS entran en el mismo segundo (nadie es dos alumnos a la vez);
      b) cadena de MON_RAFAGA_SESIONES o más sesiones con menos de 60 s entre cada una;
      c) una cuenta de ALUMNO entra desde un equipo de MON_ORIGENES_ADMIN (desde donde se
         lanza Ansible, p. ej. SMRD-18). Las sesiones del propio profesor se conservan."""
    def marca(g, motivo):
        if g['categoria'] != 'sistema':
            g['categoria'] = 'sistema'
            g['motivo'] = (g['motivo'] + '; ' if g['motivo'] else '') + motivo

    for f in filas:
        if f['tipo'] == 'ssh' and f['categoria'] == 'alumno' and f['origen'] in ips_admin:
            marca(f, 'cuenta de alumno usada desde un equipo de administración (MON_ORIGENES_ADMIN)')
    mismo_seg = defaultdict(set)
    for f in filas:
        if f['tipo'] == 'ssh':
            mismo_seg[(f['origen'], f['inicio'])].add(f['usuario'])
    for f in filas:
        if f['tipo'] == 'ssh' and len(mismo_seg[(f['origen'], f['inicio'])]) >= 2:
            marca(f, 'ráfaga automática (varios usuarios en el mismo segundo)')
    umbral = int(mc.env('MON_RAFAGA_SESIONES', '5'))
    por_origen = defaultdict(list)
    for f in filas:
        if f['tipo'] == 'ssh':
            por_origen[f['origen']].append(f)
    for lista in por_origen.values():
        lista.sort(key=lambda f: f['inicio'])
        cadena = []
        for f in lista + [None]:
            t = datetime.fromisoformat(f['inicio']) if f else None
            if cadena and (f is None or (t - datetime.fromisoformat(cadena[-1]['inicio'])).total_seconds() > 60):
                if len(cadena) >= umbral:
                    for g in cadena:
                        marca(g, f'ráfaga automática ({len(cadena)} sesiones SSH seguidas)')
                cadena = []
            if f:
                cadena.append(f)


def ultima_pasada():
    """Último resultado de cada equipo en estado/pasadas.csv."""
    out = {}
    f = mc.DATOS / 'estado' / 'pasadas.csv'
    if f.is_file():
        for r in csv.DictReader(open(f, encoding='utf-8', errors='replace')):
            if r.get('resultado') and not r['resultado'].startswith('omitido_reciente'):
                out[r['equipo']] = r
    return out


def main():
    inv = mc.inventario()
    info = mc.usuarios()
    pas = ultima_pasada()
    ips_admin = set(mc.env('MON_ORIGENES_ADMIN', '').split())
    ahora_local = datetime.now(UTC)
    sesiones, conexiones, equipos, avisos = [], [], [], []
    bruto = mc.DATOS / 'bruto'
    nombres = [e['equipo'] for e in inv]
    extra = sorted(p.name for p in bruto.iterdir() if p.is_dir() and p.name not in nombres) if bruto.is_dir() else []
    aula_de = {e['equipo']: e for e in inv}
    for eq in nombres + extra:
        e = aula_de.get(eq, dict(equipo=eq, aula=eq.split('-')[0], ip=''))
        aula = e['aula']
        E = Equipo(eq, bruto / eq)
        conex, ses_gdm, casadas = analiza_rdp(E)
        ses = analiza_sesiones(E, ses_gdm, casadas)
        enriquece_con_wtmp(E, ses)
        ses += analiza_wtmp(E, aula)
        for c in conex:
            c['ini_sesion'] = ses_gdm[c['sesion']]['ini']
            c['dudoso'] = ''
        marca_mismo_segundo(ses, conex)
        filas_s = [fila(aula, eq, s, info) for s in ses]
        filas_c = [fila(aula, eq, c, info, 'rdp') for c in conex]
        marca_rafagas(filas_s, ips_admin)
        sesiones += filas_s
        conexiones += filas_c

        r = pas.get(eq, {})
        ult = mc.desde_epoch(E.recogidas[-1][0]['epoch_local']) if E.recogidas and 'epoch_local' in E.recogidas[-1][0] else None
        jd = min((a for a, _ in E.boots.values()), default=None)
        jh = max((z for _, z in E.boots.values()), default=None)
        wd = datetime.fromtimestamp(E.wtmp[0][0], UTC) if E.wtmp else None
        dias = round((ahora_local - ult).total_seconds() / 86400, 1) if ult else ''
        equipos.append(dict(aula=aula, equipo=eq, ip=e.get('ip', ''), recogidas_ok=len(E.recogidas),
                            primera_recogida=mc.texto(mc.desde_epoch(E.recogidas[0][0]['epoch_local']))
                            if E.recogidas and 'epoch_local' in E.recogidas[0][0] else '',
                            ultima_recogida=mc.texto(ult), journal_desde=mc.texto(jd), journal_hasta=mc.texto(jh),
                            wtmp_desde=mc.texto(wd), dias_sin_leer=dias, ultimo_resultado=r.get('resultado', ''),
                            ultimo_detalle=r.get('detalle', ''), sesiones=len(filas_s), conexiones_rdp=len(filas_c),
                            minutos_rdp=round(sum(c['minutos'] for c in filas_c), 1), huecos=len(E.huecos)))
        # --- avisos ---
        if not E.recogidas:
            avisos.append(dict(aula=aula, equipo=eq, tipo='sin_datos', desde='', hasta='',
                               detalle=f"nunca se ha podido leer (última pasada: {r.get('resultado', '-')} {r.get('detalle', '')})".strip()))
        elif dias != '' and dias >= 2:
            avisos.append(dict(aula=aula, equipo=eq, tipo='sin_leer', desde=mc.texto(ult), hasta=mc.texto(ahora_local),
                               detalle=f'{dias} días sin leerse (última pasada: {r.get("resultado", "-")})'))
        if r.get('resultado') in ('error', 'no_arranca', 'omitido_wol'):
            avisos.append(dict(aula=aula, equipo=eq, tipo=r['resultado'], desde=r.get('fecha', ''), hasta='',
                               detalle=r.get('detalle', '')))
        for a, z in E.huecos:
            avisos.append(dict(aula=aula, equipo=eq, tipo='hueco_journal', desde=mc.texto(a), hasta=mc.texto(z),
                               detalle='el journal rotó antes de leerse: se pierde lo de este periodo (wtmp lo cubre a medias)'))
        for meta, _ in E.recogidas[-1:]:
            hn = meta.get('hostname', '')
            if hn and hn.lower() != eq.lower():
                avisos.append(dict(aula=aula, equipo=eq, tipo='nombre_distinto', desde=mc.texto(E.ahora), hasta='',
                                   detalle=f'el equipo con la IP de {eq} dice llamarse {hn}'))
        for f in filas_s + filas_c:
            if f['dudoso'] == 's' and f['fuente'] == 'journal':
                avisos.append(dict(aula=aula, equipo=eq, tipo='dudoso', desde=f['inicio'], hasta=f['fin'],
                                   detalle=f"{f['usuario']} ({f['tipo']}): {f['motivo']}"))

    # Las conexiones del mismo motivo salen dos veces (sesión y conexión): quitar repetidos
    vistos, av = set(), []
    for a in avisos:
        k = tuple(a.values())
        if k not in vistos:
            vistos.add(k)
            av.append(a)
    orden = lambda x: (x['aula'], x['equipo'], x['inicio'])
    salida = mc.DATOS / 'procesado'
    salida.mkdir(parents=True, exist_ok=True)
    for nombre, campos, filas in (('sesiones.csv', CAMPOS_SES, sorted(sesiones, key=orden)),
                                  ('conexiones_rdp.csv', CAMPOS_SES, sorted(conexiones, key=orden)),
                                  ('equipos.csv', CAMPOS_EQ, equipos),
                                  ('avisos.csv', CAMPOS_AV, av)):
        tmp = salida / (nombre + '.nuevo')
        with open(tmp, 'w', newline='', encoding='utf-8') as fh:
            w = csv.DictWriter(fh, fieldnames=campos)
            w.writeheader()
            w.writerows(filas)
        tmp.replace(salida / nombre)
    no_sis = [s for s in sesiones if s['categoria'] != 'sistema']
    print(f'procesa.py: {len(equipos)} equipos, {sum(1 for e in equipos if e["recogidas_ok"])} con datos, '
          f'{len(no_sis)} sesiones (+{len(sesiones) - len(no_sis)} de sistema), '
          f'{len(conexiones)} conexiones RDP, {len(av)} avisos')


if __name__ == '__main__':
    sys.exit(main())
