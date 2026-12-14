#!/usr/bin/env python3
"""moncomun.py — utilidades comunes de los scripts Python del monitor.

Todas las rutas y constantes vienen del ENTORNO (variables MON_* que exporta
comun-monitor.sh); este módulo no define rutas propias. Si se ejecuta un .py a
mano, hay que cargar antes las variables:

    source comun-monitor.sh && python3 procesa.py

Uso directo:
    python3 moncomun.py inventario     # CSV equipo,aula,ip,mac,broadcast (para recoge.sh)
    python3 moncomun.py usuarios       # CSV usuario,nombre,equipos,tipo
"""
import csv
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo


def env(nombre, defecto=None):
    v = os.environ.get(nombre, defecto)
    if v is None:
        sys.exit(f'[ERR] Falta la variable {nombre}: carga antes comun-monitor.sh')
    return v


ZONA = ZoneInfo(env('MON_ZONA', 'Europe/Madrid'))
DATOS = Path(env('MON_DATOS', '/srv/conexiones'))
IP_CONTROL = env('MON_IP_CONTROL', '10.0.32.252')
CUENTAS_LOCALES = set(env('MON_CUENTAS_LOCALES', 'usuario admdistancia').lower().split())


def aulas():
    """{'SMRD': '10.0.32', 'IABD': '10.0.72'} a partir de MON_AULAS y MON_RED_<AULA>."""
    return {a: env(f'MON_RED_{a}') for a in env('MON_AULAS').split()}


def horas_apagado(aula):
    """Horas del apagado programado del aula (vacío = no tiene)."""
    return tuple(int(h) for h in os.environ.get(f'MON_APAGADO_{aula}', '').split())


def sin_apagado():
    return set(os.environ.get('MON_SIN_APAGADO', '').split())


def inventario():
    """Equipos de las aulas monitorizadas sacados de macs.csv (fuente de verdad de las MACs).

    Devuelve lista de dicts: equipo, aula, ip, mac, broadcast. Orden: aula, número.
    """
    redes = aulas()
    out = []
    with open(env('MON_MACS'), encoding='utf-8') as f:
        for linea in f:
            linea = linea.strip()
            if not linea or linea.startswith('#') or linea.lower().startswith('mac'):
                continue
            campos = [c.strip() for c in linea.split(',')]
            if len(campos) < 3:
                continue
            mac, equipo, ipf = campos[0], campos[1].upper(), campos[2]
            aula = equipo.split('-')[0]
            if aula not in redes or not ipf.isdigit():
                continue
            red = redes[aula]
            out.append(dict(equipo=equipo, aula=aula, ip=f'{red}.{ipf}', mac=mac.lower(),
                            broadcast=f'{red}.255'))
    orden = list(redes)
    return sorted(out, key=lambda e: (orden.index(e['aula']), e['equipo']))


FILA_USUARIO = re.compile(r'^\s*\[\s*"([^"]+)",\s*"([^"]+)",\s*"[^"]*",\s*"[^"]*",\s*"([^"]+)",\s*"([AP])"')


def usuarios():
    """Usuarios de DATOS_USUARIOS de EnciendeAlumno.py (las filas comentadas no cuentan).

    {usuario: dict(nombre, equipos=[...], tipo='Alumno'|'Profesor')}
    """
    out = {}
    ruta = os.environ.get('MON_ENCIENDE_ALUMNO', '')
    if not ruta or not Path(ruta).is_file():
        return out
    for linea in open(ruta, encoding='utf-8'):
        m = FILA_USUARIO.match(linea)
        if not m or m[1] == '-':
            continue
        u = normaliza(m[1])
        d = out.setdefault(u, dict(nombre=' '.join(m[3].split()), equipos=[],
                                   tipo='Alumno' if m[4] == 'A' else 'Profesor'))
        if m[2] not in d['equipos']:
            d['equipos'].append(m[2])
    return out


def normaliza(u):
    """smrv38 / SMRV38 / SMRV38@iesmhp.local -> smrv38"""
    return (u or '').strip().lower().split('@')[0]


def categoria(usuario, origen, info_usuarios):
    """sistema | alumno | profesor | cuenta_local | otro"""
    if usuario == 'root' or (origen and origen == IP_CONTROL):
        return 'sistema'
    if usuario in info_usuarios:
        return info_usuarios[usuario]['tipo'].lower()
    if usuario in CUENTAS_LOCALES:
        return 'cuenta_local'
    return 'otro'


def local(dt):
    """datetime aware -> naive en hora local (para CSV/Excel)."""
    return dt.astimezone(ZONA).replace(tzinfo=None) if dt is not None else None


def texto(dt):
    return local(dt).strftime('%Y-%m-%d %H:%M:%S') if dt is not None else ''


def desde_epoch(s):
    return datetime.fromtimestamp(float(s), timezone.utc)


def leer_meta(ruta):
    meta = {}
    if Path(ruta).is_file():
        for linea in open(ruta, encoding='utf-8', errors='replace'):
            if '=' in linea:
                k, v = linea.rstrip('\n').split('=', 1)
                meta[k.strip()] = v.strip()
    return meta


def main():
    que = sys.argv[1] if len(sys.argv) > 1 else ''
    w = csv.writer(sys.stdout, lineterminator='\n')
    if que == 'inventario':
        for e in inventario():
            w.writerow([e['equipo'], e['aula'], e['ip'], e['mac'], e['broadcast']])
    elif que == 'usuarios':
        for u, d in sorted(usuarios().items()):
            w.writerow([u, d['nombre'], ' '.join(d['equipos']), d['tipo']])
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main()
