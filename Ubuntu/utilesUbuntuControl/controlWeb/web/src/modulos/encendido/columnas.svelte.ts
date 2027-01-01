import { api, type Conectado, type Detalle, type Equipo } from '../../lib/api';
import { hace, porcentaje, tamano } from '../../lib/texto';
import { sePuedeApagar, TEXTO, vivo } from '../../lib/vivo.svelte';

export interface Fila { e: Equipo; d?: Detalle; suyos: Conectado[]; otros: Conectado[] }
export interface Columna {
  id: string;
  nombre: string;
  /** Lo que se ve y donde busca el filtro. undefined: aún no se sabe. */
  texto: (f: Fila) => string | undefined;
  /** Para ordenar, si no vale el texto. */
  orden?: (f: Fila) => number | undefined;
  /** Parte ocupada (0 a 1): se dibuja una barra, se ordena por ella y el filtro admite «> 80» (por ciento). */
  parte?: (f: Fila) => number | undefined;
  /** Bytes: el filtro admite «< 50» (en GB). */
  bytes?: (f: Fila) => number | undefined;
  /** Está mal: va en rojo. */
  mal?: (f: Fila) => boolean;
  /** Oculta mientras no se pida. */
  oculta?: boolean;
}

const ocupa = (usado: number, total: number) => `${tamano(usado)} de ${tamano(total)}`;
const gente = (g: Conectado[]) => g.map((p) => `${p.nombre} ${p.usuario}`).join('\n');
const disco = (punto: string) => (f: Fila) => f.d?.discos?.find((x) => x.punto === punto);
function deDisco(id: string, nombre: string, punto: string): Columna {
  const d = disco(punto);
  return {
    id, nombre, oculta: true,
    texto: (f) => { const x = d(f); return x ? ocupa(x.usado, x.total) : f.d?.discos && ''; },
    parte: (f) => { const x = d(f); return x && x.total ? x.usado / x.total : undefined; },
  };
}
function libreEn(id: string, punto: string): Columna {
  const d = disco(punto), libre = (f: Fila) => d(f)?.libre;
  return {
    id, nombre: `Libre en ${punto}`, orden: libre, bytes: libre,
    texto: (f) => { const x = d(f); return x ? tamano(x.libre) : f.d?.discos && ''; },
    mal: (f) => { const x = d(f); return !!x && x.usado / x.total > 0.9; },
  };
}
function programa(id: 'vmware' | 'virtualbox' | 'vscode' | 'flatpak', nombre: string, mas?: (i: NonNullable<Detalle['instalado']>) => string): Columna {
  return {
    id, nombre,
    texto: (f) => {
      const i = f.d?.instalado;
      return i ? (i[id] ? i[id] + (mas?.(i) ?? '') : 'No instalado') : i === null ? '' : undefined;
    },
  };
}

export const COLUMNAS: Columna[] = [
  { id: 'numero', nombre: 'Número', texto: (f) => f.e.id.split('-')[1] ?? f.e.id },
  { id: 'ip', nombre: 'IP', texto: (f) => f.e.ip },
  { id: 'estado', nombre: 'Estado', oculta: true, texto: (f) => TEXTO[vivo.de(f.e.id) ?? 'apagado'] },
  { id: 'usuarios', nombre: 'Usuarios', texto: (f) => gente([...f.suyos, ...f.otros.filter((p) => p.como.length)]) },
  { id: 'otros', nombre: 'Otros perfiles', oculta: true, texto: (f) => gente(f.otros.filter((p) => !p.como.length)), orden: (f) => f.otros.filter((p) => !p.como.length).length },
  {
    id: 'memoria', nombre: 'Memoria en uso',
    texto: (f) => f.d && (f.d.ram ? ocupa(f.d.ram.total - f.d.ram.disponible, f.d.ram.total) : ''),
    parte: (f) => f.d?.ram ? 1 - f.d.ram.disponible / f.d.ram.total : undefined,
  },
  { id: 'procesador', nombre: 'Procesador', texto: (f) => f.d?.sistema?.cpu },
  {
    id: 'cpu', nombre: 'Uso del procesador',
    texto: (f) => f.d && `${porcentaje(f.d.cpu.uso)}${f.d.cpu.temp ? `, ${f.d.cpu.temp} °C` : ''}`,
    parte: (f) => f.d && f.d.cpu.uso / 100,
  },
  { id: 'grafica', nombre: 'Tarjeta gráfica', texto: (f) => f.d?.graficas.map((g) => g.nombre + (g.controlador ? '' : ' (sin controlador)')).join('\n') },
  {
    id: 'vram', nombre: 'VRAM en uso', oculta: true,
    texto: (f) => f.d && f.d.graficas.filter((g) => g.vram).map((g) => ocupa(g.vram_usada ?? 0, g.vram!)).join('\n'),
    orden: (f) => f.d && Math.max(0, ...f.d.graficas.map((g) => g.vram_usada ?? 0)),
  },
  { id: 'so', nombre: 'Sistema operativo', texto: (f) => f.d?.sistema?.so },
  libreEn('libre', '/'),
  libreEn('libreHome', '/home'),
  libreEn('libreDatos', '/datos'),
  programa('vmware', 'VMware'),
  programa('virtualbox', 'VirtualBox'),
  programa('vscode', 'VS Code'),
  programa('flatpak', 'Flatpak', (i) => `, ${i.flatpak_apps} ${i.flatpak_apps === 1 ? 'aplicación' : 'aplicaciones'}`),
  { id: 'nucleo', nombre: 'Núcleo', oculta: true, texto: (f) => f.d?.sistema?.nucleo },
  {
    id: 'encendido', nombre: 'Encendido hace', oculta: true,
    texto: (f) => f.d?.sistema && hace(f.d.sistema.encendido), orden: (f) => f.d?.sistema && -f.d.sistema.encendido,
  },
  deDisco('raiz', 'Disco del sistema', '/'),
  deDisco('home', 'Disco de /home', '/home'),
  deDisco('datos', 'Disco de /datos', '/datos'),
  { id: 'avisos', nombre: 'Avisos', oculta: true, texto: (f) => f.d?.avisos?.map((a) => a.texto).join('\n'), orden: (f) => f.d?.avisos?.length },
];

const CADA = 30_000, COMPLETA = 300_000, A_LA_VEZ = 5; // ms entre preguntas a un equipo; discos, programas y avisos, cada COMPLETA
const ESPERA_MAXIMA = 600_000; // ms: si no deja entrar, insistir haría que el equipo nos penalizase
const GUARDADO = 'controlweb.columnas'; // solo lo que se ha cambiado: así las columnas nuevas salen solas
const compara = new Intl.Collator('es', { numeric: true, sensitivity: 'base' }).compare;
const llano = (t: string) => t.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

function guardadas(): string[] {
  let cambios: Record<string, boolean> = {};
  try {
    cambios = JSON.parse(localStorage.getItem(GUARDADO) ?? '{}');
  } catch { /* el navegador no deja */ }
  return COLUMNAS.filter((c) => cambios[c.id] ?? !c.oculta).map((c) => c.id);
}

/** Lo que vale para un filtro: un trozo de texto o, en las que llevan cifras, «> 80» o «< 20»: por ciento o GB. */
function pasa(c: Columna, f: Fila, filtro: string): boolean {
  const m = (c.parte ?? c.bytes) && /^([<>])\s*(\d+(?:[.,]\d+)?)\s*(%|gb|tb)?$/i.exec(filtro.trim());
  if (m) {
    const hay = c.parte ? c.parte(f) : c.bytes!(f);
    const tope = +m[2]!.replace(',', '.') * (c.parte ? 0.01 : m[3]?.toLowerCase() === 'tb' ? 2 ** 40 : 2 ** 30);
    return hay !== undefined && (m[1] === '>' ? hay > tope : hay < tope);
  }
  return llano(c.texto(f) ?? '').includes(llano(filtro.trim()));
}

/** El modo tabla de un aula: qué columnas se ven, el orden, los filtros y los datos que se piden a cada equipo. */
export class Tabla {
  visibles = $state(guardadas());
  orden = $state({ id: 'numero', baja: false });
  filtros = $state<Record<string, string>>({});
  datos = $state<Record<string, Detalle>>({});
  /** Por qué no se sabe nada de un equipo. */
  fallos = $state<Record<string, string>>({});

  columnas = $derived(COLUMNAS.filter((c) => this.visibles.includes(c.id)));
  filtrada = $derived(this.columnas.some((c) => this.filtros[c.id]?.trim()));

  alterna(id: string) {
    this.visibles = this.visibles.includes(id) ? this.visibles.filter((x) => x !== id) : [...this.visibles, id];
    delete this.filtros[id];
    if (this.orden.id === id) this.orden = { id: 'numero', baja: false };
    try {
      localStorage.setItem(GUARDADO, JSON.stringify(Object.fromEntries(
        COLUMNAS.map((c) => [c.id, this.visibles.includes(c.id)] as const).filter(([i, ve]) => ve === !!COLUMNAS.find((c) => c.id === i)!.oculta))));
    } catch { /* se recordará solo hasta cerrar la página */ }
  }
  ordena(id: string) {
    this.orden = { id, baja: this.orden.id === id && !this.orden.baja };
  }

  filas(equipos: Equipo[], personas: (e: Equipo) => { suyos: Conectado[]; otros: Conectado[] }): Fila[] {
    const c = COLUMNAS.find((x) => x.id === this.orden.id)!, signo = this.orden.baja ? -1 : 1;
    const numero = c.orden ?? c.parte;
    return equipos
      .map((e) => ({ e, d: this.datos[e.id], ...personas(e) }))
      .filter((f) => this.columnas.every((x) => !this.filtros[x.id]?.trim() || pasa(x, f, this.filtros[x.id]!)))
      .map((f) => ({ f, v: numero ? numero(f) : c.texto(f) || undefined }))
      .sort((a, b) => {
        if (a.v === undefined || b.v === undefined) return Number(a.v === undefined) - Number(b.v === undefined); // sin dato, al final
        return signo * (typeof a.v === 'number' ? a.v - (b.v as number) : compara(a.v, b.v as string)) || compara(a.f.e.id, b.f.e.id);
      })
      .map((x) => x.f);
  }

  /** Pregunta a los equipos encendidos, pocos a la vez, mientras la tabla esté a la vista. Devuelve cómo parar. */
  vigila(ids: () => string[], aLaVista: () => boolean): () => void {
    const toca: Record<string, number> = {}, completa: Record<string, number> = {}, espera: Record<string, number> = {};
    const enCurso = new Set<string>();
    let sigue = true;
    const pregunta = async (id: string) => {
      enCurso.add(id);
      const entera = Date.now() >= (completa[id] ?? 0);
      try {
        const nuevo = await api.ficha(id, entera);
        if (!sigue) return;
        this.datos[id] = { ...this.datos[id], ...nuevo };
        delete this.fallos[id];
        delete espera[id];
        if (entera) completa[id] = Date.now() + COMPLETA;
        toca[id] = Date.now() + CADA;
      } catch (e) {
        if (!sigue) return;
        this.fallos[id] = (e as Error).message;
        espera[id] = Math.min(ESPERA_MAXIMA, 2 * (espera[id] ?? CADA));
        toca[id] = Date.now() + espera[id];
      } finally {
        enCurso.delete(id);
        if (sigue) vuelta();
      }
    };
    const vuelta = () => {
      if (!aLaVista()) return;
      const encendidos = ids().filter((id) => sePuedeApagar(vivo.de(id)));
      for (const id of Object.keys(this.datos)) {
        if (encendidos.includes(id)) continue;
        for (const x of [this.datos, this.fallos, toca, completa, espera]) delete x[id]; // al volver a encenderse, todo de nuevo
      }
      for (const id of encendidos) {
        if (enCurso.size >= A_LA_VEZ) break;
        if (!enCurso.has(id) && Date.now() >= (toca[id] ?? 0)) pregunta(id);
      }
    };
    vuelta();
    const reloj = setInterval(vuelta, 1000);
    return () => {
      sigue = false;
      clearInterval(reloj);
    };
  }
}
