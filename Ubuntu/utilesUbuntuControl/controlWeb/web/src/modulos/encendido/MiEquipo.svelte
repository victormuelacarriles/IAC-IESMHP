<script lang="ts">
  import type { Ficha } from '../../lib/api';
  import { copia, enciende } from '../../lib/avisos.svelte';
  import { cuando } from '../../lib/texto';
  import { sePuedeApagar, sePuedeEncender, vivo } from '../../lib/vivo.svelte';
  import Pantalla from './Pantalla.svelte';

  let { equipo }: { equipo: Ficha } = $props();
  const tiempos = $derived(equipo.tiempos);
  let pidiendo = $state(false);
  const estado = $derived(vivo.de(equipo.id));
  const fallido = $derived(vivo.equipos[equipo.id]?.fallido);
  const limite = $derived(tiempos.limite < 120 ? `${tiempos.limite} segundos` : `${Math.round(tiempos.limite / 60)} minutos`);

  async function pulsa() {
    pidiendo = true;
    await enciende([equipo.id]);
    pidiendo = false;
  }
</script>

<article class={{ compacta: sePuedeApagar(estado) }}>
  <Pantalla {equipo} rotulo={equipo.id} medida="grande" />
  <div class="texto">
    <h1>Tu equipo es {equipo.id}</h1>
    <div aria-live="polite">
      {#if estado === 'apagado'}
        <p>Está apagado.</p>
      {:else if estado === 'arrancando'}
        <p>Está arrancando. Puedes dejar esta página abierta: avisará cuando puedas conectarte.</p>
      {:else if estado === 'encendido'}
        <p>Ya responde. Falta que esté disponible el escritorio remoto.</p>
      {:else if estado === 'listo'}
        <p>Ya puedes conectarte por escritorio remoto a esta dirección:</p>
      {:else if estado === 'apagando'}
        <p>Se está apagando.</p>
      {:else if estado === 'reiniciando'}
        <p>Se está reiniciando. Esta página avisará cuando puedas conectarte.</p>
      {:else if estado === 'fallo'}
        <p>No ha respondido en {limite}{fallido ? ` (último intento: ${cuando(fallido.cuando)})` : ''}. Puede estar desenchufado. Inténtalo otra vez o avisa a tu profesor.</p>
      {/if}
    </div>
    {#if estado === 'listo'}
      <p class="direccion"><strong>{equipo.ip}</strong><button class="boton suave chico" onclick={() => copia(equipo.ip)}>Copiar</button></p>
    {:else if sePuedeEncender(estado)}
      <button class="boton" onclick={pulsa} disabled={pidiendo}>{estado === 'fallo' ? 'Volver a intentarlo' : 'Encender'}</button>
    {/if}
  </div>
</article>

<style>
  article { display: grid; gap: 1.5rem; max-width: 40rem; margin: 0 auto; }
  /* Encendido, debajo va la ficha: aquí, lo justo. */
  .compacta { margin-bottom: 1.25rem; }
  @media (min-width: 48rem) {
    .compacta { grid-template-columns: 17rem 1fr; align-items: center; max-width: 52rem; }
  }
  .texto { display: grid; align-content: start; justify-items: start; gap: 0.75rem; }
  h1 { font-size: 1.6rem; }
  .boton:not(.chico) { min-width: 12rem; min-height: 54px; font-size: 1.15rem; }
  .direccion { display: flex; flex-wrap: wrap; align-items: center; gap: 0.5rem 1rem; }
  .direccion strong { font-size: 1.5rem; font-variant-numeric: tabular-nums; }
</style>
