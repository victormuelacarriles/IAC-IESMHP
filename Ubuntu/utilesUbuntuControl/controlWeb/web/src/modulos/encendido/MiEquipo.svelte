<script lang="ts">
  import type { Ficha, Perfil } from '../../lib/api';
  import { avisos, enciende } from '../../lib/avisos.svelte';
  import { sePuedeEncender, vivo } from '../../lib/vivo.svelte';
  import Pantalla from './Pantalla.svelte';

  let { equipo, tiempos, compacto = false }: { equipo: Ficha; tiempos: Perfil['tiempos']; compacto?: boolean } = $props();
  let pidiendo = $state(false);
  const estado = $derived(vivo.de(equipo.id));
  const limite = $derived(tiempos.limite < 120 ? `${tiempos.limite} segundos` : `${Math.round(tiempos.limite / 60)} minutos`);

  async function pulsa() {
    pidiendo = true;
    await enciende([equipo.id]);
    pidiendo = false;
  }
  async function copia() {
    try {
      await navigator.clipboard.writeText(equipo.ip);
      avisos.pon('Dirección copiada.');
    } catch {
      avisos.pon(`No se ha podido copiar. La dirección es ${equipo.ip}.`, true);
    }
  }
</script>

<article class={{ compacto }}>
  <Pantalla id={equipo.id} {tiempos} rotulo={equipo.id} medida={compacto ? 'media' : 'grande'} />
  <div class="texto">
    {#if compacto}<h2>Tu equipo en {equipo.id.split('-')[0]}</h2>{:else}<h1>Tu equipo es {equipo.id}</h1>{/if}
    <div aria-live="polite">
      {#if estado === 'apagado'}
        <p>Está apagado.</p>
      {:else if estado === 'arrancando'}
        <p>Está arrancando.{#if !compacto} Puedes dejar esta página abierta: avisará cuando puedas conectarte.{/if}</p>
      {:else if estado === 'encendido'}
        <p>Ya responde. Falta que esté disponible el escritorio remoto.</p>
      {:else if estado === 'listo'}
        <p>Ya puedes conectarte por escritorio remoto a esta dirección:</p>
      {:else if estado === 'fallo'}
        <p>No ha respondido en {limite}. Puede estar desenchufado. Inténtalo otra vez{compacto ? '.' : ' o avisa a tu profesor.'}</p>
      {/if}
    </div>
    {#if estado === 'listo'}
      <p class="direccion"><strong>{equipo.ip}</strong><button class="boton suave chico" onclick={copia}>Copiar</button></p>
    {:else if sePuedeEncender(estado)}
      <button class="boton" onclick={pulsa} disabled={pidiendo}>{estado === 'fallo' ? 'Volver a intentarlo' : 'Encender'}</button>
    {/if}
  </div>
</article>

<style>
  article { display: grid; gap: 1.5rem; max-width: 40rem; margin: 0 auto; }
  .texto { display: grid; align-content: start; justify-items: start; gap: 0.75rem; }
  h1 { font-size: 1.6rem; }
  article:not(.compacto) .boton:not(.chico) { min-width: 12rem; min-height: 54px; font-size: 1.15rem; }
  .direccion { display: flex; flex-wrap: wrap; align-items: center; gap: 0.5rem 1rem; }
  .direccion strong { font-size: 1.5rem; font-variant-numeric: tabular-nums; }
  .compacto { grid-template-columns: 10.5rem 1fr; gap: 1rem; max-width: none; margin: 0; padding: 1rem; border: 1px solid var(--linea); border-radius: 14px; background: var(--panel); }
  .compacto .texto { gap: 0.4rem; }
  .compacto h2 { font-size: 1.05rem; }
  .compacto p { font-size: 0.95rem; line-height: 1.4; }
  .compacto .direccion strong { font-size: 1.1rem; }
  @media (max-width: 30rem) {
    .compacto { grid-template-columns: 8rem 1fr; }
  }
</style>
