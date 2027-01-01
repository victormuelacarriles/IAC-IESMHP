import { api, type Apagado } from './api';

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

/**
 * Pide apagar o reiniciar y cuenta el resultado. «avisados»: la gente con sesión que se le ha enseñado, por equipo.
 * De los que un programa impide y se pueden forzar no dice nada: lo pregunta la ventana.
 */
export async function apaga(equipos: string[], avisados: Record<string, string[]>, reiniciar: boolean, forzar: string[]): Promise<Apagado | undefined> {
  const gerundio = reiniciar ? 'Reiniciando' : 'Apagando';
  try {
    const r = await api.apaga(equipos, avisados, reiniciar, forzar);
    const n = r.apagando.length;
    if (n) avisos.pon(n === 1 ? `${gerundio} ${r.apagando[0]}.` : `${gerundio} ${n} equipos.`);
    for (const [e, f] of Object.entries(r.fallidos)) if (!f.forzable) avisos.pon(`${e} no se ha ${reiniciar ? 'reiniciado' : 'apagado'}: ${f.motivo}.`, true);
    return r;
  } catch (error) {
    avisos.pon((error as Error).message, true);
  }
}

/** Borra el perfil de un alumno y cuenta el resultado. Devuelve si ya no lo tiene. */
export async function borraPerfil(equipo: string, usuario: string, confirmacion: string): Promise<boolean> {
  try {
    const r = await api.borraPerfil(equipo, usuario, confirmacion);
    if (r.incompleto) avisos.pon(`${usuario} ya no tiene perfil en ${equipo}, pero quedan archivos que no se han podido borrar.`, true);
    else avisos.pon(`Borrado el perfil de ${usuario} en ${equipo}.${r.acabado ? '' : ' El espacio se irá liberando en unos minutos.'}`);
    return true;
  } catch (error) {
    avisos.pon((error as Error).message, true);
    return false;
  }
}

export async function copia(ip: string) {
  try {
    await navigator.clipboard.writeText(ip);
    avisos.pon(`Dirección ${ip} copiada.`);
  } catch {
    avisos.pon(`No se ha podido copiar. La dirección es ${ip}.`, true);
  }
}
