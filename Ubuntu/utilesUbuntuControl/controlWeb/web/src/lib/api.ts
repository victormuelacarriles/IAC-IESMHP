export type Estado = 'apagado' | 'arrancando' | 'encendido' | 'listo' | 'apagando' | 'reiniciando' | 'fallo';
/** «como»: local, RDP, SSH o abierta (sesión que nadie usa ahora). Vacío: solo tiene perfil en el equipo. */
export interface Conectado { usuario: string; nombre: string; como: string[] }
export interface Apagado { apagando: string[]; ocupados: Record<string, Conectado[]>; fallidos: Record<string, { motivo: string; forzable: boolean }> }
/** Estado detallado de un equipo (api/app/equipo.py). Lo que no se ha podido averiguar llega como null o no llega. */
export interface Detalle {
  /** «en_lista»: está en la lista de usuarios del centro; si no, podría ser un profesor. «borrable»: se puede borrar su perfil. */
  sesiones: { usuario: string; nombre: string; en_lista: boolean; borrable: boolean; como: string; ip: string; desde: number | null }[];
  perfiles: { usuario: string; nombre: string; en_lista: boolean; borrable: boolean }[];
  /** Solo a un alumno: cuántos más tienen la sesión abierta. De ellos no le llega nada más. */
  otros?: number;
  ram: {
    total: number; libre: number; cache: number; programas: number; disponible: number; swap: number; swap_usada: number;
    arc: { usado: number; maximo: number; aciertos: number | null } | null;
  } | null;
  graficas: { nombre: string; vram: number | null; vram_usada: number | null; uso: number | null; temp: number | null; controlador: string | null }[];
  cpu: { uso: number; hilos: number; temp: number | null };
  /** Desde aquí, solo en la ficha completa. */
  discos?: { punto: string; tipo: string; origen: string; total: number; usado: number; libre: number; pool: string | null }[];
  pools?: { nombre: string; salud: string; dedup: number | null; compresion: number | null; revisando: boolean; revision: number | null; errores: number | null }[];
  programas?: { nombre: string; usuario: string | null; memoria: number; cpu: number }[];
  /** Versión de cada programa; vacía, no está instalado. */
  instalado?: { vmware: string; virtualbox: string; vscode: string; flatpak: string; flatpak_apps: number } | null;
  sistema?: { so: string; nucleo: string; encendido: number; cpu: string };
  avisos?: { grave: boolean; texto: string }[];
}
/** Lo que ocupa una carpeta. «otras»: cuántas pequeñas van juntas; «sueltos»: archivos que no están en ninguna. */
export interface Carpeta { nombre: string; tam: number; hijas: Carpeta[]; otras: number; tam_otras: number; sueltos: number }
/** «reciente»: fecha de su archivo más nuevo (segundos de época); 0, no tiene ninguno; null, no se sabe. */
export interface Carpetas extends Carpeta { reciente: number | null }
export interface Tiempos { arranque: number; limite: number }
export interface Ficha { id: string; ip: string; real: boolean; tiempos: Tiempos }
export interface Equipo extends Ficha { usuarios: { usuario: string; nombre: string }[] }
export interface Perfil {
  usuario: string;
  nombre: string;
  profesor: boolean;
  equipos: Ficha[];
  aulas: { id: string; equipos: Equipo[] }[];
}
export interface Modo { usuarios: 'reales' | 'simulados'; simulados: boolean; reales: string[]; cuentas: { usuario: string; clave: string; texto: string }[] }

export class ErrorApi extends Error {
  constructor(public codigo: number, mensaje: string) {
    super(mensaje);
  }
}

async function pide<T>(metodo: string, ruta: string, cuerpo?: unknown): Promise<T> {
  let r: Response;
  try {
    r = await fetch(`/api/${ruta}`, {
      method: metodo,
      headers: cuerpo === undefined ? {} : { 'Content-Type': 'application/json' },
      body: cuerpo === undefined ? undefined : JSON.stringify(cuerpo),
    });
  } catch {
    throw new ErrorApi(0, 'No hay conexión con el servidor. Comprueba la red o la VPN.');
  }
  if (r.ok) return (r.status === 204 ? undefined : await r.json()) as T;
  const detalle = await r.json().then((d) => d.detail, () => undefined);
  throw new ErrorApi(r.status, typeof detalle === 'string' ? detalle : 'El servidor no ha podido atender la petición. Inténtalo otra vez.');
}

export const api = {
  modo: () => pide<Modo>('GET', 'modo'),
  sesion: () => pide<Perfil>('GET', 'sesion'),
  entra: (usuario: string, clave: string) => pide<Perfil>('POST', 'sesion', { usuario, clave }),
  sale: () => pide<void>('DELETE', 'sesion'),
  enciende: (equipos: string[]) => pide<{ encendiendo: string[] }>('POST', 'encendido', { equipos }),
  carpetas: (equipo: string, usuario: string) => pide<Carpetas>('GET', `encendido/carpetas/${encodeURIComponent(equipo)}/${encodeURIComponent(usuario)}`),
  apaga: (equipos: string[], avisados: Record<string, string[]>, reiniciar: boolean, forzar: string[]) =>
    pide<Apagado>('POST', 'encendido/apaga', { equipos, avisados, reiniciar, forzar }),
  ficha: (equipo: string, completa: boolean) => pide<Detalle>('GET', `encendido/ficha/${encodeURIComponent(equipo)}?completa=${completa}`),
  /** «acabado»: ya no queda nada; si no, el equipo sigue borrando. «incompleto»: algo no se ha podido borrar. */
  borraPerfil: (equipo: string, usuario: string, confirmacion: string) =>
    pide<{ acabado: boolean; incompleto: boolean }>('POST', 'encendido/borra-perfil', { equipo, usuario, confirmacion }),
  reinicia: () => pide<void>('POST', 'simulacion/reinicia'),
};
