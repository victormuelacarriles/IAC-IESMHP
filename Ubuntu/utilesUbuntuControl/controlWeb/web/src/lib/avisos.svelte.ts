import { api } from './api';

class Avisos {
  lista = $state<{ n: number; texto: string; malo: boolean }[]>([]);
  #n = 0;

  pon(texto: string, malo = false) {
    const n = ++this.#n;
    this.lista.push({ n, texto, malo });
    setTimeout(() => (this.lista = this.lista.filter((a) => a.n !== n)), malo ? 8000 : 4000);
  }
}

export const avisos = new Avisos();

/** Pide el encendido y cuenta el resultado. Devuelve si el servidor lo ha aceptado. */
export async function enciende(equipos: string[]): Promise<boolean> {
  try {
    const { encendiendo: e } = await api.enciende(equipos);
    avisos.pon(e.length === 0 ? 'Ya estaba en marcha.' : e.length === 1 ? `Encendiendo ${e[0]}.` : `Encendiendo ${e.length} equipos.`);
    return true;
  } catch (error) {
    avisos.pon((error as Error).message, true);
    return false;
  }
}
