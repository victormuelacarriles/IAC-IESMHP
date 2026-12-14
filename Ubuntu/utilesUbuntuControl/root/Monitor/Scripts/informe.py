#!/usr/bin/env python3
"""informe.py — Excel de conexiones de las aulas a partir de procesado/*.csv.

Salida: $MON_DATOS/informes/Conexiones_aulas_<AAAA-MM-DD>.xlsx (y el enlace
Conexiones_aulas_ultimo.xlsx apuntando al último).

Hojas: Consulta usuario (desplegable) · Resumen usuarios · Resumen equipos ·
Equipo x Usuario · Avisos · Cómo se ha medido · Conexiones RDP · Sesiones · Métricas (oculta).

Las sesiones de categoría "sistema" (root, la VM de control, ráfagas de Ansible) NO
entran en el Excel; siguen en procesado/sesiones.csv.

Fórmulas sencillas (INDEX/MATCH, COUNTIFS, SUMIFS): sin FILTER, XLOOKUP ni matrices
dinámicas, para que funcione igual en LibreOffice. Los agregados pesados (días distintos,
primera/última...) se calculan aquí y se escriben como valores: con miles de filas,
SUMPRODUCT/COUNTIF acumulados hacen que LibreOffice tarde minutos en abrir.

Uso: source comun-monitor.sh && python3 informe.py
"""
import csv
import os
import sys
from collections import Counter, defaultdict
from datetime import datetime

try:
    from openpyxl import Workbook
    from openpyxl.formatting.rule import ColorScaleRule, DataBarRule
    from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
    from openpyxl.utils import get_column_letter as L
    from openpyxl.worksheet.datavalidation import DataValidation
except ImportError:
    sys.exit('[ERR] Falta openpyxl: apt install python3-openpyxl')

import moncomun as mc

LISTA_MAX = 300           # filas de la lista cronológica de "Consulta usuario"
MEDIDAS = [('rdp_con', 'RDP conectado\n(exacto)'), ('rdp', 'RDP sesión\nabierta'), ('ssh', 'SSH'),
           ('local_grafico', 'Local\ngráfico'), ('local_texto', 'Local\ntexto')]
NOMBRE_TIPO = {'rdp': 'RDP', 'ssh': 'SSH', 'local_grafico': 'Local gráfico', 'local_texto': 'Local texto'}

F = 'Arial'
font, bold = Font(name=F, size=10), Font(name=F, size=10, bold=True)
big, title = Font(name=F, size=12, bold=True), Font(name=F, size=14, bold=True)
white = Font(name=F, size=10, bold=True, color='FFFFFF')
note = Font(name=F, size=9, italic=True, color='595959')
red = Font(name=F, size=10, color='C00000')
AZUL, VERDE, GRIS = (PatternFill('solid', fgColor=c) for c in ('1F4E78', '548235', '595959'))
AZUL_S, VERDE_S = PatternFill('solid', fgColor='DDEBF7'), PatternFill('solid', fgColor='E2EFDA')
AMARILLO = PatternFill('solid', fgColor='FFFF00')
thin = Side(style='thin', color='BFBFBF')
box = Border(left=thin, right=thin, top=thin, bottom=thin)
center = Alignment(horizontal='center', vertical='center', wrap_text=True)
FECHA, HMM = 'dd/mm/yyyy hh:mm', '[h]:mm'


def header(ws, row, labels, col0=1, fill=AZUL):
    for i, v in enumerate(labels, col0):
        c = ws.cell(row, i, v)
        c.font, c.fill, c.alignment, c.border = white, fill, center, box


def boxed(ws, r1, r2, c1, c2):
    for row in ws.iter_rows(min_row=r1, max_row=r2, min_col=c1, max_col=c2):
        for cell in row:
            cell.font, cell.border = font, box


def anchos(ws, lista):
    for i, w in enumerate(lista, 1):
        ws.column_dimensions[L(i)].width = w


def fecha(s):
    return datetime.fromisoformat(s) if s else None


def leer(nombre):
    ruta = mc.DATOS / 'procesado' / nombre
    if not ruta.is_file():
        sys.exit(f'[ERR] No existe {ruta}: ejecuta antes procesa.py')
    return list(csv.DictReader(open(ruta, encoding='utf-8')))


def main():
    ses = [s for s in leer('sesiones.csv') if s['categoria'] != 'sistema']
    con = [c for c in leer('conexiones_rdp.csv') if c['categoria'] != 'sistema']
    equipos = leer('equipos.csv')
    avisos = leer('avisos.csv')
    n_sistema = sum(1 for s in leer('sesiones.csv') if s['categoria'] == 'sistema')
    info = mc.usuarios()
    for x in ses + con:
        x['minutos'] = float(x['minutos'])
        x['ini'], x['fin_dt'] = fecha(x['inicio']), fecha(x['fin'])
    ses.sort(key=lambda x: x['ini'])
    con.sort(key=lambda x: x['ini'])
    hoy = datetime.now(mc.ZONA).replace(tzinfo=None)

    # ---- usuarios ----
    usuarios = set(info) | {x['usuario'] for x in ses + con}
    cat = {}
    for x in ses + con:
        cat.setdefault(x['usuario'], x['categoria'])
    TIPO = {'alumno': 'Alumno', 'profesor': 'Profesor', 'cuenta_local': 'Cuenta local', 'otro': 'Otro'}
    ficha = {}
    for u in usuarios:
        d = info.get(u)
        nombre = d['nombre'] if d else '(no está en EnciendeAlumno)'
        ficha[u] = dict(nombre=nombre, equipos=' '.join(d['equipos']) if d else '',
                        tipo=d['tipo'] if d else TIPO.get(cat.get(u, 'otro'), 'Otro'))
    orden_tipo = {'Alumno': 0, 'Profesor': 1, 'Cuenta local': 2, 'Otro': 3}
    orden = sorted(usuarios, key=lambda u: (orden_tipo.get(ficha[u]['tipo'], 9), ficha[u]['nombre'].lower(), u))
    etiqueta = {u: f"{ficha[u]['nombre']} ({u})" for u in orden}
    eq_info = {e['equipo']: e for e in equipos}

    def desde_equipo(u):
        fs = [f for e in ficha[u]['equipos'].split() if e in eq_info
              for f in (eq_info[e]['journal_desde'], eq_info[e]['wtmp_desde']) if f]
        return fecha(min(fs)) if fs else None

    # ---- métricas por usuario y medida ----
    grupos = defaultdict(list)
    for c in con:
        grupos[(c['usuario'], 'rdp_con')].append(c)
    for s in ses:
        grupos[(s['usuario'], s['tipo'])].append(s)

    def metricas(lst):
        if not lst:
            return [0, 0, 0, 0, 0, None, None, 0]
        mins = [x['minutos'] for x in lst]
        return [len(lst), round(sum(mins), 2), round(sum(mins) / len(lst), 2), max(mins),
                len({x['ini'].date() for x in lst}), min(x['ini'] for x in lst), max(x['fin_dt'] for x in lst),
                sum(1 for x in lst if x['cierre'] in ('estimado', 'desconocido'))]

    wb = Workbook()

    # ================= datos: Conexiones RDP / Sesiones =================
    def hoja_datos(ws, filas, fill, con_tipo):
        cab = ['Aula', 'Equipo', 'Usuario', 'Nombre', 'Categoría'] + (['Tipo'] if con_tipo else []) + \
              ['Origen (IP)', 'Inicio', 'Fin', 'Minutos', 'Duración', 'Cierre', 'Fuente', 'Dudoso', 'Clave (no tocar)']
        header(ws, 1, cab, fill=fill)
        k = Counter()
        claves = {}
        for x in reversed(filas):                 # clave usuario#1 = la más reciente
            k[x['usuario']] += 1
            claves[id(x)] = f"{x['usuario']}#{k[x['usuario']]}"
        for x in filas:
            fila = [x['aula'], x['equipo'], x['usuario'], x['nombre'], x['categoria']] + \
                   ([NOMBRE_TIPO.get(x['tipo'], x['tipo'])] if con_tipo else []) + \
                   [x['origen'], x['ini'], x['fin_dt'], x['minutos'], x['minutos'] / 1440, x['cierre'],
                    x['fuente'], x['motivo'] if x['dudoso'] == 's' else '', claves[id(x)]]
            ws.append(fila)
        last = len(filas) + 1
        o = 1 if con_tipo else 0
        boxed(ws, 2, last, 1, len(cab))
        for row in ws.iter_rows(min_row=2, max_row=last):
            row[6 + o].number_format = row[7 + o].number_format = FECHA
            row[8 + o].number_format = '#,##0.0'
            row[9 + o].number_format = '[h]:mm:ss'
            row[13 + o].font = note
            if row[10 + o].value in ('estimado', 'desconocido'):
                row[10 + o].font = red
        anchos(ws, [7, 10, 13, 30, 12] + ([13] if con_tipo else []) + [14, 17, 17, 9, 10, 14, 9, 40, 14])
        ws.freeze_panes = 'A2'
        ws.auto_filter.ref = f'A1:{L(len(cab))}{max(last, 2)}'
        q = f"'{ws.title}'"
        col = {n: L(i) for i, n in enumerate(cab, 1)}
        rng = lambda n: f"{q}!${col[n]}$2:${col[n]}${max(last, 2)}"
        return dict(q=q, last=max(last, 2), US=rng('Usuario'), EQ=rng('Equipo'), MIN=rng('Minutos'),
                    CLAVE=rng('Clave (no tocar)'), TIPO=rng('Tipo') if con_tipo else None, col=col)

    wc = wb.active
    wc.title = 'Conexiones RDP'
    C = hoja_datos(wc, con, AZUL, False)
    wsd = wb.create_sheet('Sesiones')
    S = hoja_datos(wsd, ses, VERDE, True)

    # ================= Métricas (oculta) =================
    wmx = wb.create_sheet('Métricas')
    header(wmx, 1, ['Clave', 'Número', 'Minutos', 'Media (min)', 'Más larga (min)', 'Días distintos',
                    'Primera', 'Última', 'Sin duración exacta'], fill=GRIS)
    for u in orden:
        for med, _ in MEDIDAS:
            wmx.append([f'{u}|{med}'] + metricas(grupos.get((u, med), [])))
    mlast = wmx.max_row
    for row in wmx.iter_rows(min_row=2, max_row=mlast):
        row[6].number_format = row[7].number_format = FECHA
    wmx.sheet_state = 'hidden'
    MX = lambda col: f"'Métricas'!${col}$2:${col}${mlast}"

    # ================= Resumen usuarios =================
    wu = wb.create_sheet('Resumen usuarios', 0)
    wu['A1'], wu['A1'].font = 'Conexiones por usuario — aulas ' + ' y '.join(mc.aulas()), title
    wu['A2'] = (f'Generado el {hoy:%d/%m/%Y %H:%M}. RDP conectado = tiempo real con el cliente conectado (journal). '
                'RDP sesión = tiempo con la sesión abierta (incluye ratos desconectado). Sin sesiones de sistema.')
    wu['A2'].font = note
    cab = ['Usuario', 'Nombre', 'Nombre (usuario)', 'Equipo(s)', 'Tipo',
           'Conexiones RDP', 'RDP conectado (h:mm)', 'Sesiones RDP', 'RDP sesión abierta (h:mm)',
           'Sesiones SSH', 'SSH (h:mm)', 'Sesiones local gráfico', 'Sesiones local texto',
           'Días con actividad', 'Primera actividad', 'Última actividad', 'Datos de su equipo desde']
    header(wu, 4, cab)
    uf = 5
    for k, u in enumerate(orden):
        r = uf + k
        m = {med: metricas(grupos.get((u, med), [])) for med, _ in MEDIDAS}
        todos = [x for med, _ in MEDIDAS for x in grupos.get((u, med), [])]
        vals = [u, ficha[u]['nombre'], etiqueta[u], ficha[u]['equipos'], ficha[u]['tipo'],
                m['rdp_con'][0], m['rdp_con'][1] / 1440, m['rdp'][0], m['rdp'][1] / 1440,
                m['ssh'][0], m['ssh'][1] / 1440, m['local_grafico'][0], m['local_texto'][0],
                len({x['ini'].date() for x in todos}), min((x['ini'] for x in todos), default=None),
                max((x['fin_dt'] for x in todos), default=None), desde_equipo(u)]
        for col, v in enumerate(vals, 1):
            wu.cell(r, col, v)
    ul = uf + len(orden) - 1
    ut = ul + 1
    wu.cell(ut, 1, 'TOTAL')
    for col in (6, 7, 8, 9, 10, 11, 12, 13):
        wu.cell(ut, col, f'=SUM({L(col)}{uf}:{L(col)}{ul})')
    boxed(wu, uf, ut, 1, len(cab))
    for row in wu.iter_rows(min_row=uf, max_row=ut, max_col=len(cab)):
        for i in (6, 8, 10):
            row[i].number_format = HMM
        for i in (5, 7, 9, 11, 12, 13):
            row[i].number_format = '0;-0;'
            row[i].alignment = Alignment(horizontal='center')
        row[14].number_format = row[15].number_format = FECHA
        row[16].number_format = 'dd/mm/yyyy'
    for cell in wu[ut][:len(cab)]:
        cell.font, cell.fill = bold, AZUL_S
    wu.conditional_formatting.add(f'G{uf}:G{ul}', DataBarRule(start_type='num', start_value=0, end_type='max',
                                                            color='5B9BD5', showValue=True))
    anchos(wu, [11, 30, 40, 16, 10, 11, 12, 10, 13, 10, 10, 10, 10, 10, 16, 16, 13])
    wu.row_dimensions[4].height = 45
    wu.freeze_panes = 'C5'
    wu.auto_filter.ref = f'A4:{L(len(cab))}{ul}'

    # ================= Consulta usuario =================
    wq = wb.create_sheet('Consulta usuario', 0)
    wq['A1'], wq['A1'].font = 'Consulta de conexiones por usuario', title
    wq['A2'] = 'Elige el usuario en la celda amarilla (desplegable). Todo lo demás se calcula solo.'
    wq['A2'].font = note
    wq['A4'], wq['A4'].font = 'Usuario:', big
    primero = max(orden, key=lambda u: metricas(grupos.get((u, 'rdp_con'), []))[1]) if orden else ''
    wq['B4'] = etiqueta.get(primero, '')
    wq['B4'].font, wq['B4'].fill, wq['B4'].border = big, AMARILLO, box
    wq.merge_cells('B4:F4')
    dv = DataValidation(type='list', formula1=f"='Resumen usuarios'!$C${uf}:$C${max(ul, uf)}", allow_blank=False,
                        showErrorMessage=True, errorTitle='Usuario no válido', error='Elige un usuario de la lista.')
    wq.add_data_validation(dv)
    dv.add('B4')
    RU = "'Resumen usuarios'"
    look = lambda col: f'=IFERROR(INDEX({RU}!${col}${uf}:${col}${ul},MATCH($B$4,{RU}!$C${uf}:$C${ul},0)),"")'
    for k, (lab, col, fmt) in enumerate([('Código de usuario', 'A', None), ('Nombre', 'B', None),
                                         ('Equipo(s) asignado(s)', 'D', None), ('Tipo', 'E', None),
                                         ('Datos de su equipo desde', 'Q', 'dd/mm/yyyy')]):
        r = 6 + k
        a, b = wq.cell(r, 1, lab), wq.cell(r, 2, look(col))
        a.font, b.font, a.border, b.border = bold, font, box, box
        b.alignment = Alignment(horizontal='left')
        if fmt:
            b.number_format = fmt
        wq.merge_cells(start_row=r, start_column=2, end_row=r, end_column=6)
    header(wq, 12, ['Medida'] + [t for _, t in MEDIDAS])
    wq.row_dimensions[12].height = 32
    filas = [  # (etiqueta, columna de Métricas, divisor, formato)
        ('Número de conexiones / sesiones', 'B', None, '0'),
        ('Tiempo total (h:mm)', 'C', 1440, HMM),
        ('Tiempo total (minutos)', 'C', None, '#,##0.0'),
        ('Tiempo total (horas)', 'C', 60, '#,##0.00'),
        ('Media por conexión / sesión (h:mm)', 'D', 1440, HMM),
        ('La más larga (h:mm)', 'E', 1440, HMM),
        ('Días distintos', 'F', None, '0'),
        ('Primera', 'G', None, FECHA),
        ('Última', 'H', None, FECHA),
        ('Sin duración exacta (estimada o desconocida)', 'I', None, '0'),
    ]
    for k, (lab, col, div, fmt) in enumerate(filas):
        r = 13 + k
        a = wq.cell(r, 1, lab)
        a.font, a.border = bold, box
        for j, (med, _) in enumerate(MEDIDAS):
            f = f'INDEX({MX(col)},MATCH($B$6&"|{med}",{MX("A")},0))'
            if col in ('G', 'H'):
                v = f'=IFERROR(IF({f}="","-",{f}),"-")'
            else:
                v = f'=IFERROR({f}{"/" + str(div) if div else ""},0)'
            c = wq.cell(r, 2 + j, v)
            c.font, c.border, c.number_format = font, box, fmt
            c.alignment = Alignment(horizontal='right')
            c.fill = AZUL_S if j == 0 else VERDE_S
    for col in range(1, 7):
        wq.cell(13, col).font = wq.cell(14, col).font = big
    wq['A23'] = ('RDP conectado: rato con el cliente RDP conectado (exacto, journal). RDP sesión abierta: incluye ratos '
                 'desconectado con la sesión abierta. Las sesiones de wtmp sin cierre cuentan con duración estimada o 0.')
    wq['A23'].font = note

    # desglose por equipo (columnas H..O)
    c0 = 8
    header(wq, 4, ['Equipo', 'Conexiones RDP', 'RDP conectado', 'Sesiones RDP', 'Sesiones SSH', 'SSH (h:mm)',
                   'Sesiones local'], col0=c0)
    wq.row_dimensions[4].height = 30
    eqs = [e['equipo'] for e in equipos]
    tipo_s = S['TIPO']
    for k, eq in enumerate(eqs):
        r = 5 + k
        E = f'{L(c0)}{r}'
        wq.cell(r, c0, eq)
        wq.cell(r, c0 + 1, f'=COUNTIFS({C["US"]},$B$6,{C["EQ"]},{E})')
        wq.cell(r, c0 + 2, f'=SUMIFS({C["MIN"]},{C["US"]},$B$6,{C["EQ"]},{E})/1440')
        wq.cell(r, c0 + 3, f'=COUNTIFS({S["US"]},$B$6,{S["EQ"]},{E},{tipo_s},"RDP")')
        wq.cell(r, c0 + 4, f'=COUNTIFS({S["US"]},$B$6,{S["EQ"]},{E},{tipo_s},"SSH")')
        wq.cell(r, c0 + 5, f'=SUMIFS({S["MIN"]},{S["US"]},$B$6,{S["EQ"]},{E},{tipo_s},"SSH")/1440')
        wq.cell(r, c0 + 6, f'=COUNTIFS({S["US"]},$B$6,{S["EQ"]},{E},{tipo_s},"Local*")')
    er = 5 + len(eqs)
    wq.cell(er, c0, 'TOTAL')
    for col in range(c0 + 1, c0 + 7):
        wq.cell(er, col, f'=SUM({L(col)}5:{L(col)}{er - 1})')
    boxed(wq, 5, er, c0, c0 + 6)
    for r in range(5, er + 1):
        for col in range(c0, c0 + 7):
            wq.cell(r, col).alignment = Alignment(horizontal='center')
        for col in (c0 + 1, c0 + 3, c0 + 4, c0 + 6):
            wq.cell(r, col).number_format = '0;-0;'
        wq.cell(r, c0 + 2).number_format = wq.cell(r, c0 + 5).number_format = '[h]:mm;-[h]:mm;'
    for col in range(c0, c0 + 7):
        wq.cell(er, col).font, wq.cell(er, col).fill = bold, AZUL_S

    # listas cronológicas (de la más reciente a la más antigua)
    def lista(r0, c, D, n_max, titulo, fill, cols, cab):
        wq.cell(r0 - 1, c, titulo).font = big
        header(wq, r0, ['Nº'] + cab, col0=c, fill=fill)
        for k in range(1, n_max + 1):
            r = r0 + k
            num = f'${L(c)}{r}'
            wq.cell(r, c, f'=IF(ISNA(MATCH($B$6&"#{k}",{D["CLAVE"]},0)),"",{k})')
            for j, nombre in enumerate(cols, 1):
                s = D['col'][nombre]
                wq.cell(r, c + j, f'=IF({num}="","",INDEX({D["q"]}!${s}$2:${s}${D["last"]},'
                                  f'MATCH($B$6&"#"&{num},{D["CLAVE"]},0)))')
                if nombre in ('Inicio', 'Fin'):
                    wq.cell(r, c + j).number_format = FECHA
                if nombre == 'Duración':
                    wq.cell(r, c + j).number_format = '[h]:mm:ss'
        boxed(wq, r0 + 1, r0 + n_max, c, c + len(cols))

    cuenta_c = Counter(x['usuario'] for x in con)
    cuenta_s = Counter(x['usuario'] for x in ses)
    n_c = min(max(cuenta_c.values(), default=1), LISTA_MAX)
    n_s = min(max(cuenta_s.values(), default=1), LISTA_MAX)
    r0 = max(26, er + 3)
    lista(r0, 1, C, n_c, f'Conexiones RDP (exacto), de la más reciente (máx. {LISTA_MAX})', AZUL,
          ['Equipo', 'Origen (IP)', 'Inicio', 'Fin', 'Duración', 'Cierre'],
          ['Equipo', 'Origen (IP)', 'Inicio', 'Fin', 'Duración', 'Cierre'])
    lista(r0, 9, S, n_s, f'Sesiones de todos los tipos, de la más reciente (máx. {LISTA_MAX})', VERDE,
          ['Equipo', 'Tipo', 'Origen (IP)', 'Inicio', 'Fin', 'Duración', 'Cierre'],
          ['Equipo', 'Tipo', 'Origen (IP)', 'Inicio', 'Fin', 'Duración', 'Cierre'])
    anchos(wq, [44, 15, 15, 15, 15, 15, 3, 10, 11, 16, 16, 16, 16, 16, 16, 14])
    wq.freeze_panes = 'A5'

    # ================= Resumen equipos =================
    wr = wb.create_sheet('Resumen equipos', 2)
    wr['A1'], wr['A1'].font = 'Uso por equipo y cobertura de los datos', title
    wr['A2'] = ('Cada equipo tiene datos desde una fecha distinta: para comparar, usa "Minutos RDP por día". '
                'Días sin leer > 1 = el equipo no se ha podido leer (ver hoja Avisos).')
    wr['A2'].font = note
    cab = ['Aula', 'Equipo', 'IP', 'Journal desde', 'Journal hasta', 'wtmp desde', 'Última lectura',
           'Días sin leer', 'Lecturas OK', 'Última pasada', 'Conexiones RDP', 'Horas RDP conectado',
           'Minutos RDP por día', 'Sesiones RDP', 'Sesiones SSH', 'Sesiones local', 'Usuarios distintos',
           'Sesiones de sistema']
    header(wr, 4, cab)
    sis_eq = Counter(s['equipo'] for s in leer('sesiones.csv') if s['categoria'] == 'sistema')
    for k, e in enumerate(equipos):
        r = 5 + k
        eq = e['equipo']
        ce = [x for x in con if x['equipo'] == eq]
        se = [x for x in ses if x['equipo'] == eq]
        mins = sum(x['minutos'] for x in ce)
        jd, jh = fecha(e['journal_desde']), fecha(e['journal_hasta'])
        dias_cub = (jh - jd).total_seconds() / 86400 if jd and jh else 0
        vals = [e['aula'], eq, e['ip'], jd, jh, fecha(e['wtmp_desde']), fecha(e['ultima_recogida']),
                float(e['dias_sin_leer']) if e['dias_sin_leer'] else 'nunca', int(e['recogidas_ok'] or 0),
                (e['ultimo_resultado'] + (f": {e['ultimo_detalle']}" if e['ultimo_detalle'] else '')),
                len(ce), mins / 60, mins / dias_cub if dias_cub > 0.5 else 0,
                sum(1 for x in se if x['tipo'] == 'rdp'), sum(1 for x in se if x['tipo'] == 'ssh'),
                sum(1 for x in se if x['tipo'].startswith('local')),
                len({x['usuario'] for x in ce + se}), sis_eq.get(eq, 0)]
        for col, v in enumerate(vals, 1):
            wr.cell(r, col, v)
        if vals[7] == 'nunca' or (isinstance(vals[7], float) and vals[7] > 1.5):
            wr.cell(r, 8).font = red
    rl = 4 + len(equipos)
    boxed(wr, 5, rl, 1, len(cab))
    for row in wr.iter_rows(min_row=5, max_row=rl, max_col=len(cab)):
        for i in (3, 4, 5, 6):
            row[i].number_format = 'dd/mm/yyyy hh:mm'
        row[7].number_format = '0.0'
        row[11].number_format = row[12].number_format = '#,##0.0'
        for i in (0, 1, 7, 8, 10, 13, 14, 15, 16, 17):
            row[i].alignment = Alignment(horizontal='center')
        if row[7].value == 'nunca':
            row[7].font = red
    if rl >= 5:
        wr.conditional_formatting.add(f'M5:M{rl}', DataBarRule(start_type='num', start_value=0, end_type='max',
                                                              color='5B9BD5', showValue=True))
    anchos(wr, [7, 10, 13, 16, 16, 16, 16, 9, 9, 34, 11, 11, 11, 10, 10, 10, 10, 10])
    wr.row_dimensions[4].height = 45
    wr.freeze_panes = 'C5'
    wr.auto_filter.ref = f'A4:{L(len(cab))}{max(rl, 5)}'

    # ================= Equipo x Usuario (RDP conectado) =================
    wm = wb.create_sheet('Equipo x Usuario', 3)
    wm['A1'], wm['A1'].font = 'Minutos con el cliente RDP conectado: usuario (filas) x equipo (columnas)', title
    wm['A2'] = 'Celdas vacías = 0. Recuadro negro = equipo asignado al usuario en EnciendeAlumno.py.'
    wm['A2'].font = note
    mat = defaultdict(float)
    for x in con:
        mat[(x['usuario'], x['equipo'])] += x['minutos']
    eq_con = [e for e in eqs if any(mat.get((u, e)) for u in orden)]
    us_con = sorted({u for u, _ in mat}, key=lambda u: -sum(v for (uu, _), v in mat.items() if uu == u))
    header(wm, 4, ['Usuario', 'Nombre', 'Equipo(s)'] + eq_con + ['TOTAL'])
    med = Side('medium', '000000')
    for k, u in enumerate(us_con):
        r = 5 + k
        wm.cell(r, 1, u); wm.cell(r, 2, ficha[u]['nombre']); wm.cell(r, 3, ficha[u]['equipos'])
        for j, e in enumerate(eq_con):
            c = wm.cell(r, 4 + j, round(mat[(u, e)], 1) if mat.get((u, e)) else None)
            if e in ficha[u]['equipos'].split():
                c.border = Border(left=med, right=med, top=med, bottom=med)
        wm.cell(r, 4 + len(eq_con), f'=SUM(D{r}:{L(3 + len(eq_con))}{r})').font = bold
    ml = 4 + len(us_con)
    for row in wm.iter_rows(min_row=5, max_row=ml, min_col=4, max_col=4 + len(eq_con)):
        for cell in row:
            cell.number_format = '#,##0'
            cell.alignment = Alignment(horizontal='center')
    if us_con and eq_con:
        wm.conditional_formatting.add(f'D5:{L(3 + len(eq_con))}{ml}', ColorScaleRule(
            start_type='num', start_value=0, start_color='FFFFFF', end_type='max', end_color='2E75B6'))
    anchos(wm, [12, 30, 16] + [9] * (len(eq_con) + 1))
    wm.row_dimensions[4].height = 30
    wm.freeze_panes = 'D5'

    # ================= Avisos =================
    wa = wb.create_sheet('Avisos', 4)
    wa['A1'], wa['A1'].font = 'Avisos: equipos sin leer, huecos y casos dudosos', title
    wa['A2'] = 'Sin datos / sin leer / no arranca = falta información de ese equipo; el resto de hojas no lo incluye.'
    wa['A2'].font = note
    header(wa, 4, ['Tipo', 'Aula', 'Equipo', 'Desde', 'Hasta', 'Detalle'])
    prioridad = {'sin_datos': 0, 'no_arranca': 1, 'omitido_wol': 1, 'error': 2, 'sin_leer': 3,
                 'hueco_journal': 4, 'nombre_distinto': 5, 'dudoso': 6}
    for k, a in enumerate(sorted(avisos, key=lambda a: (prioridad.get(a['tipo'], 9), a['equipo'], a['desde']))):
        r = 5 + k
        for col, v in enumerate([a['tipo'], a['aula'], a['equipo'], fecha(a['desde']) if a['desde'][:2] == '20' else a['desde'],
                                 fecha(a['hasta']) if a['hasta'][:2] == '20' else a['hasta'], a['detalle']], 1):
            wa.cell(r, col, v)
        if prioridad.get(a['tipo'], 9) <= 2:
            wa.cell(r, 1).font = red
    al = 4 + len(avisos)
    boxed(wa, 5, max(al, 5), 1, 6)
    for row in wa.iter_rows(min_row=5, max_row=max(al, 5)):
        row[3].number_format = row[4].number_format = FECHA
    anchos(wa, [16, 7, 10, 17, 17, 110])
    wa.freeze_panes = 'A5'
    wa.auto_filter.ref = f'A4:F{max(al, 5)}'

    # ================= Cómo se ha medido =================
    cc = Counter(s['cierre'] for s in ses)
    wn = wb.create_sheet('Cómo se ha medido', 5)
    txt = [
        ('Cómo se ha medido', title), ('', font),
        ('Recogida', bold),
        ('La VM de control lee por SSH (root, solo lectura) cada equipo encendido a las 11:00 y a las 18:00. A las 05:10 despierta '
         'por Wake-on-LAN los que llevan casi un día sin leerse, los lee y los vuelve a apagar si nadie se ha conectado.', font),
        ('Se guarda: el journal (solo GDM, escritorio remoto, SSH, login y logind), la lista de arranques, /var/log/wtmp y las '
         'sesiones abiertas en ese momento. Cada recogida pide lo nuevo desde la anterior (con 1 h de solape, deduplicado).', font),
        ('', font),
        ('Tipos de acceso', bold),
        ('RDP: escritorio remoto de GNOME (puerto 3389). Se dan dos medidas:', font),
        ('   - RDP conectado (exacto): desde que el cliente se conecta ("CapsAdvertise" del gnome-remote-desktop-daemon de la '
         'sesión del usuario) hasta que se desconecta, cierra sesión o se apaga el equipo. Las reconexiones cuentan como conexión nueva.', font),
        ('   - RDP sesión abierta: desde que se abre la sesión hasta que se cierra, incluidos los ratos desconectado.', font),
        ('SSH: sesiones PAM de sshd (puerto 22). Local gráfico: inicio de sesión en GDM sin IP de origen. Local texto: login en tty1-6.', font),
        ('', font),
        ('Fuentes', bold),
        ('Journal (exacto): cubre solo las últimas 2-4 semanas de cada equipo (journald guarda 100 ficheros como máximo); por eso se '
         'recoge dos veces al día y se va acumulando.', font),
        ('wtmp (aproximado): llega hasta la instalación (octubre de 2026). Solo se usa para lo que el journal ya no tiene.', font),
        (f'   - Sesiones RDP de wtmp sin cierre: se supone que acabaron en el siguiente apagado programado (21, 23, 01, 03, 05 o 07 h). '
         f'Validado: 57 de 72 exactas, 93% del tiempo real. Aparecen como "estimado" ({cc.get("estimado", 0)}).', font),
        (f'   - SSH y sesiones locales de wtmp: la imagen no registra su cierre; cuentan como sesión con 0 minutos ("desconocido": '
         f'{cc.get("desconocido", 0)}).', font),
        ('', font),
        ('Qué NO cuenta', bold),
        (f'Sesiones de "sistema" ({n_sistema}, solo en procesado/sesiones.csv): las de root, las que vienen de la VM de control '
         f'({mc.IP_CONTROL}: recogida y apagado programado) y las ráfagas automáticas de Ansible (cuentas de alumno usadas desde '
         f'{os.environ.get("MON_ORIGENES_ADMIN", "-")}, varios usuarios en el mismo segundo o 5+ sesiones SSH seguidas).', font),
        ('Inicios de sesión RDP que no llegan a mostrar escritorio (reintentos, cuelgues de amdgpu): son sesión, pero no conexión; '
         'salen como dudosos en Avisos.', font),
        ('', font),
        ('Casos dudosos', bold),
        ('Dos usuarios que entran por RDP en el mismo segundo y equipo (pasó en SMRD-08 el 30/11): el reparto puede ir cruzado.', font),
        ('Los PID se reutilizan entre arranques: todas las sesiones se identifican por (arranque, PID).', font),
        ('', font),
        ('Origen de las IP: 10.0.32.254 = entrada desde casa por FortiClient; 10.0.32.138 = SMRD-18 (profesor).', font),
        ('Nombres de los usuarios: matriz DATOS_USUARIOS de EnciendeAlumno.py. Datos personales: uso docente y técnico, no difundir.', font),
        (f'Sistema de monitorización v{os.environ.get("MON_VERSION", "?")} — Ubuntu/utilesUbuntuControl/root/Monitor del repo IAC-IESMHP.', note),
    ]
    for i, (t, f) in enumerate(txt, 1):
        wn.cell(i, 1, t).font = f
    wn.column_dimensions['A'].width = 150

    # ================= guardar =================
    wb.active = 0
    wb.calculation.fullCalcOnLoad = True
    dest = mc.DATOS / 'informes'
    dest.mkdir(parents=True, exist_ok=True)
    out = dest / f'Conexiones_aulas_{hoy:%Y-%m-%d}.xlsx'
    tmp = out.with_suffix('.xlsx.nuevo')
    wb.save(tmp)
    tmp.replace(out)
    enlace = dest / 'Conexiones_aulas_ultimo.xlsx'
    if enlace.is_symlink() or enlace.exists():
        enlace.unlink()
    enlace.symlink_to(out.name)
    print(f'informe.py: {out} ({len(orden)} usuarios, {len(con)} conexiones RDP, {len(ses)} sesiones, '
          f'{len(avisos)} avisos)')


if __name__ == '__main__':
    sys.exit(main())
