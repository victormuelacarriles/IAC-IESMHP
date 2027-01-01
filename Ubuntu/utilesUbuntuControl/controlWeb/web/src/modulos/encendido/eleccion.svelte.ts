import { tick } from 'svelte';
import type { Detalle, Equipo, Perfil } from '../../lib/api';

const delEnlace = () => decodeURIComponent(location.hash.slice(1));

/** Qué se está viendo: un aula, o un equipo si la dirección acaba en «#IABD-14» (así funciona el botón Atrás). */
class Eleccion {
  #n = $state(0);
  #equipo = $state(delEnlace());
  /** Del equipo abierto: lo averigua la ficha y lo enseña la cabecera. */
  sistema = $state<Detalle['sistema']>();
  #altura = 0; // por dónde iba el mosaico al abrir un equipo

  constructor() {
    history.scrollRestoration = 'manual';
    addEventListener('hashchange', async () => {
      if (!this.#equipo) this.#altura = scrollY;
      this.#equipo = delEnlace();
      await tick();
      scrollTo(0, this.#equipo ? 0 : this.#altura);
    });
  }

  equipo = (p: Perfil): Equipo | undefined => p.aulas.flatMap((a) => a.equipos).find((e) => e.id === this.#equipo);
  aula = (p: Perfil) => p.aulas.find((a) => a.equipos.some((e) => e.id === this.#equipo)) ?? p.aulas[this.#n] ?? p.aulas[0]!;

  /** Muestra un aula; si había un equipo abierto, lo deja. */
  ve(n: number) {
    if (n !== this.#n) this.#altura = 0;
    this.#n = n;
    if (this.#equipo) location.hash = '';
  }
}

export const eleccion = new Eleccion();
