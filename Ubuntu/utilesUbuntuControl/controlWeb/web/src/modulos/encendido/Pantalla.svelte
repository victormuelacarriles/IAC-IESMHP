<script lang="ts">
  import type { Ficha } from '../../lib/api';
  import { fade } from 'svelte/transition';
  import { rapidez } from '../../lib/movimiento';
  import { minutos, TEXTO, vivo } from '../../lib/vivo.svelte';

  let { equipo, rotulo, medida = 'mosaico' }: {
    equipo: Ficha;
    rotulo: string;
    medida?: 'mosaico' | 'grande';
  } = $props();

  const estado = $derived(vivo.de(equipo.id) ?? 'apagado');
  const encendido = $derived(estado === 'encendido' || estado === 'listo');
  const segundos = $derived(vivo.segundos(equipo.id));
  // La luz sube deprisa al principio y nunca llega arriba del todo hasta que el equipo responde.
  const altura = $derived(
    estado === 'arrancando' ? 0.08 + 0.8 * (1 - Math.exp((-1.6 * segundos) / equipo.tiempos.arranque))
    : estado === 'apagando' ? 0.12 + 0.88 * Math.exp(-segundos / 7)
    : estado === 'reiniciando' ? 0.5
    : encendido ? 1 : 0,
  );
</script>

<div class="pantalla {estado} {medida}" style:--altura={altura}>
  <span class="luz"></span>
  <span class="rotulo">{rotulo}</span>
  {#if encendido}<span class="ip" in:fade={{ duration: rapidez(400) }}>{equipo.ip}</span>{/if}
  <span class="estado">
    {TEXTO[estado]}{#if estado === 'arrancando' || estado === 'reiniciando'}<span class="tiempo" aria-hidden="true">{minutos(segundos)}</span>{/if}
  </span>
</div>

<style>
  .pantalla {
    position: relative;
    display: flex;
    flex-direction: column;
    justify-content: space-between;
    overflow: hidden;
    isolation: isolate;
    aspect-ratio: 16 / 10;
    padding: 0.6em 0.75em;
    border-radius: var(--radio);
    background: var(--pantalla);
    color: #fff;
    transition: color 0.5s;
  }
  .luz {
    position: absolute;
    inset: 0;
    z-index: -1;
    background: var(--arrancando);
    transform: scaleY(var(--altura));
    transform-origin: bottom;
    transition: transform 0.9s var(--suave), background-color 0.7s;
  }
  .luz::before {
    content: '';
    position: absolute;
    inset: 0;
    background: linear-gradient(to top, transparent 55%, rgb(255 255 255 / 0.22));
    opacity: 0;
    transition: opacity 0.5s;
  }
  .arrancando .luz::before, .reiniciando .luz::before { animation: respira 1.8s ease-in-out infinite; }
  @keyframes respira { 0%, 100% { opacity: 0.25; } 50% { opacity: 1; } }
  .apagado { color: var(--apagado); }
  .apagado .luz, .fallo .luz { background: var(--pantalla); }
  .encendido .luz, .apagando .luz, .reiniciando .luz { background: var(--encendido); }
  .listo .luz { background: var(--listo); }
  .listo::after {
    content: '';
    position: absolute;
    inset: 0;
    background: #fff;
    opacity: 0;
    animation: destello 0.9s ease-out;
  }
  @keyframes destello { from { opacity: 0.45; } to { opacity: 0; } }
  .fallo { color: var(--fallo); box-shadow: inset 0 0 0 2px var(--fallo); }

  .rotulo { font-size: 2em; font-weight: 750; font-stretch: 118%; line-height: 1; letter-spacing: -0.01em; white-space: nowrap; }
  .ip { margin-top: auto; font-weight: 600; font-variant-numeric: tabular-nums; line-height: 1.35; }
  .estado { display: flex; justify-content: space-between; gap: 0.5em; font-size: 0.9em; font-weight: 600; line-height: 1.2; }
  .tiempo { font-variant-numeric: tabular-nums; }
  /* cqw: la letra, según lo ancha que salga la tarjeta. */
  .grande { container-type: inline-size; aspect-ratio: 16 / 9; padding: clamp(1rem, 4vw, 2rem); border-radius: 16px; }
  .grande .rotulo { font-size: 13.8cqw; }
  .grande .ip { font-size: clamp(1.1rem, 6cqw, 2rem); }
  .grande .estado { font-size: clamp(1rem, 4.5cqw, 1.5rem); }
</style>
