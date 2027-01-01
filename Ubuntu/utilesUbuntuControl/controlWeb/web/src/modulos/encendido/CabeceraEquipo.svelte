<script lang="ts">
  import type { Equipo } from '../../lib/api';
  import { copia, enciende } from '../../lib/avisos.svelte';
  import { hace } from '../../lib/texto';
  import { sePuedeApagar, sePuedeEncender, TEXTO, vivo } from '../../lib/vivo.svelte';
  import Apagar from './Apagar.svelte';
  import { eleccion } from './eleccion.svelte';

  /** El equipo abierto, en el centro de la franja superior: qué es, cómo está y qué se puede hacer con él. */
  let { equipo }: { equipo: Equipo } = $props();
  let orden = $state<'apagar' | 'reiniciar'>();
  let pidiendo = $state(false);
  const estado = $derived(vivo.de(equipo.id) ?? 'apagado');
  const s = $derived(eleccion.sistema);

  async function pulsaEncender() {
    pidiendo = true;
    await enciende([equipo.id]);
    pidiendo = false;
  }
  const enfoca = (titulo: HTMLElement) => titulo.focus({ preventScroll: true });
</script>

<div class="equipo">
  <div class="datos">
    <div class="linea">
      <h1 tabindex="-1" {@attach enfoca}>{equipo.id}</h1>
      <span class="estado {estado}">{TEXTO[estado]}</span>
      <span class="ip">{equipo.ip}</span>
      <button class="boton suave chico" onclick={() => copia(equipo.ip)}>Copiar</button>
    </div>
    {#if s}<p>{[s.so, `núcleo ${s.nucleo}`, `encendido hace ${hace(s.encendido)}`].filter(Boolean).join(', ')}</p>{/if}
  </div>
  <div class="ordenes">
    {#if sePuedeApagar(estado)}
      <button class="boton suave" onclick={() => (orden = 'reiniciar')}>Reiniciar</button>
      <button class="boton peligro" onclick={() => (orden = 'apagar')}>Apagar</button>
    {:else if sePuedeEncender(estado)}
      <button class="boton" disabled={pidiendo} onclick={pulsaEncender}>Encender</button>
    {/if}
  </div>
</div>
{#if orden}<Apagar equipos={[equipo.id]} reiniciar={orden === 'reiniciar'} alCerrar={() => (orden = undefined)} />{/if}

<style>
  .equipo { display: flex; flex: 1; align-items: center; justify-content: center; gap: 0.75rem 2rem; min-width: 0; }
  .datos { min-width: 0; }
  .linea { display: flex; flex-wrap: wrap; align-items: center; gap: 0.1rem 0.75rem; }
  h1 { font-size: 1.7rem; font-stretch: 118%; white-space: nowrap; outline: none; }
  p { color: var(--tenue); font-size: 0.85rem; }
  .estado { padding: 0.15rem 0.6rem; border-radius: 6px; background: var(--encendido); color: #fff; font-size: 0.85rem; font-weight: 620; }
  .estado.listo { background: var(--listo); }
  .estado.arrancando { background: var(--arrancando); }
  .estado.apagado, .estado.fallo { background: var(--pantalla); }
  .ip { font-size: 1.1rem; font-weight: 620; font-variant-numeric: tabular-nums; }
  .ordenes { display: flex; flex: none; gap: 0.5rem; }
  /* Sin sitio en una línea: el equipo baja a la suya. */
  @media (max-width: 98rem) {
    .equipo { flex-basis: 100%; order: 2; justify-content: space-between; padding-top: 0.5rem; border-top: 1px solid var(--linea); }
  }
  @media (max-width: 48rem) {
    .equipo { flex-wrap: wrap; }
    .ordenes { width: 100%; }
    .ordenes .boton { flex: 1; }
  }
</style>
