export type Estado = 'apagado' | 'arrancando' | 'encendido' | 'listo' | 'fallo';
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
  reinicia: () => pide<void>('POST', 'simulacion/reinicia'),
};
