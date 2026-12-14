#!/usr/bin/env python3
"""importa-historico.py — Convierte una recogida manual antigua (la del análisis RDP del
12/12/2026) al formato de bruto/ para que entre en los informes.

Entrada (lo que generaron los scripts de ~/Problemas/RDPanalisis/):
  <logs>/<EQ>.rdp.log     journal en formato short-iso (cualquier filtrado)
  <logs>/<EQ>.boots.txt   salida de "journalctl --list-boots"
  <wtmp>/<EQ>.wtmp        copia de /var/log/wtmp (opcional)

Salida: $MON_DATOS/bruto/<EQ>/<AAAA-MM-DD_HHMM>_historico/ con journal.json.gz, boots.txt,
wtmp.gz y meta.txt. No toca estado/: la primera recogida real pide el journal entero y
procesa.py usa lo histórico solo para lo anterior al primer evento real. El _BOOT_ID de cada línea se deduce de boots.txt por la hora (el
short-iso no lo trae), con la misma regla que analiza_rdp_v2.py.

Uso:
  source comun-monitor.sh
  python3 importa-historico.py --logs ~/Problemas/RDPanalisis/2026-12-12/logs_combinados \\
      --wtmp ~/Problemas/RDPanalisis/2026-12-12/wtmp --hora 2026-12-12T18:46:26+01:00
"""
import argparse
import gzip
import json
import re
import shutil
from datetime import datetime, timedelta
from pathlib import Path

import moncomun as mc
from procesa import LINEA_BOOT, _fecha_tz

LINEA = re.compile(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:?\d\d) (\S+) (.+?)\[(\d+)\]: (.*)$')


def boots_txt(ruta):
    out = []
    for linea in ruta.read_text(errors='replace').splitlines():
        m = LINEA_BOOT.match(linea)
        if m:
            out.append((int(m[1]), m[2], _fecha_tz(m[3], m[4], m[5]), _fecha_tz(m[6], m[7], m[8])))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--logs', required=True, type=Path)
    ap.add_argument('--wtmp', type=Path)
    ap.add_argument('--hora', required=True, help='hora de la recogida, ISO con zona (p. ej. 2026-12-12T18:46:26+01:00)')
    a = ap.parse_args()
    hora = datetime.fromisoformat(a.hora)
    if hora.tzinfo is None:
        hora = hora.replace(tzinfo=mc.ZONA)
    sello = mc.local(hora).strftime('%Y-%m-%d_%H%M') + '_historico'
    for log in sorted(a.logs.glob('*.rdp.log')):
        eq = log.name.split('.')[0]
        fb = a.logs / f'{eq}.boots.txt'
        if not fb.is_file():
            print(f'{eq}: falta {fb.name}, se salta')
            continue
        bl = boots_txt(fb)
        dest = mc.DATOS / 'bruto' / eq / sello
        if dest.exists():
            shutil.rmtree(dest)
        dest.mkdir(parents=True)
        n = 0
        with gzip.open(dest / 'journal.json.gz', 'wt', encoding='utf-8') as out:
            for i, linea in enumerate(log.read_text(errors='replace').splitlines()):
                m = LINEA.match(linea)
                if not m:
                    continue
                t = datetime.fromisoformat(m[1])
                boot = next((b for _, b, ini, fin in bl if ini <= t <= fin + timedelta(seconds=5)), 'fuera_de_arranque')
                # µs = segundo + nº de línea: conserva el orden del fichero dentro del mismo segundo
                rt = int(t.timestamp()) * 1_000_000 + (i % 1_000_000)
                out.write(json.dumps({'__REALTIME_TIMESTAMP': str(rt), '_BOOT_ID': boot,
                                      'SYSLOG_IDENTIFIER': m[3].rstrip(']'), 'SYSLOG_PID': m[4],
                                      'MESSAGE': m[5]}, ensure_ascii=False) + '\n')
                n += 1
        shutil.copy(fb, dest / 'boots.txt')
        fw = a.wtmp / f'{eq}.wtmp' if a.wtmp else None
        if fw and fw.is_file():
            with open(fw, 'rb') as src, gzip.open(dest / 'wtmp.gz', 'wb') as dst:
                shutil.copyfileobj(src, dst)
        actual = max(bl)[1] if bl else ''
        (dest / 'meta.txt').write_text(
            f'version_remoto=historico\nhostname={eq}\nepoch_remoto={int(hora.timestamp())}\n'
            f'fecha_remota={hora.isoformat()}\nboot_id={actual}\ndesde_pedido=0\nequipo={eq}\n'
            f'pasada=historico\nepoch_local={int(hora.timestamp())}\nfecha_local={hora.isoformat()}\n'
            f'despertado=n\norigen={log.resolve()}\n')
        print(f'{eq}: {n} líneas, {len(bl)} arranques{", wtmp" if (dest / "wtmp.gz").exists() else ""} -> {dest}')


if __name__ == '__main__':
    main()
