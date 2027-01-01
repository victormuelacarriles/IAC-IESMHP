import { prefersReducedMotion } from 'svelte/motion';

/** Duración de una animación, o 0 si la persona ha pedido menos movimiento en su sistema. */
export const rapidez = (ms: number) => (prefersReducedMotion.current ? 0 : ms);
