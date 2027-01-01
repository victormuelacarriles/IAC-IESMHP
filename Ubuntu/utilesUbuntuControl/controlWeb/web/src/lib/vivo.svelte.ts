import { api, ErrorApi, type Estado } from './api';

interface Situacion { estado: Estado; desde: number }

/** Estado de los equipos, al día por una conexión abierta con el servidor (SSE). */
class Vivo {
  equipos = $state<Record<string, Situacion>>({});
  conectado = $state(true);
  #reloj = $state(Date.now());
  #desfase = 0;
  #fuente?: EventSource;
  #tic?: ReturnType<typeof setInterval>;
  #reintento?: ReturnType<typeof setTimeout>;

  conecta(alCaducar: () => void) {
    this.desconecta();
    this.#tic = setInterval(() => (this.#reloj = Date.now()), 500);
    this.#abre(alCaducar);
  }

  #abre(alCaducar: () => void) {
    const f = (this.#fuente = new EventSource('/api/encendido/eventos'));
    f.onopen = () => (this.conectado = true);
    f.onmessage = (m) => {
      const datos = JSON.parse(m.data) as { ahora: number; equipos: Record<string, Situacion> };
      this.#desfase = datos.ahora - Date.now();
      this.#reloj = Date.now();
      Object.assign(this.equipos, datos.equipos);
    };
    f.onerror = async () => {
      this.conectado = false;
      if (f.readyState !== EventSource.CLOSED) return; // el navegador reintenta solo
      const caducada = await api.sesion().then(() => false, (e) => e instanceof ErrorApi && e.codigo === 401);
      if (this.#fuente !== f) return;
      if (caducada) alCaducar();
      else this.#reintento = setTimeout(() => this.#abre(alCaducar), 3000);
    };
  }

  desconecta() {
    this.#fuente?.close();
    this.#fuente = undefined;
    clearInterval(this.#tic);
    clearTimeout(this.#reintento);
    this.equipos = {};
    this.conectado = true;
  }

  de(id: string): Estado | undefined {
    return this.equipos[id]?.estado;
  }

  /** Segundos que lleva el equipo en su estado actual, según el reloj del servidor. */
  segundos(id: string): number {
    const e = this.equipos[id];
    return e ? Math.max(0, Math.floor((this.#reloj + this.#desfase - e.desde) / 1000)) : 0;
  }
}

export const vivo = new Vivo();

export const sePuedeEncender = (e: Estado | undefined) => e === 'apagado' || e === 'fallo';
export const minutos = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;

export const TEXTO: Record<Estado, string> = {
  apagado: 'Apagado',
  arrancando: 'Arrancando',
  encendido: 'Encendido',
  listo: 'Listo',
  fallo: 'No arranca',
};
