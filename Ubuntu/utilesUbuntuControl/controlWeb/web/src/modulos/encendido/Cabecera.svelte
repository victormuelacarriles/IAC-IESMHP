<script lang="ts">
  import type { Perfil } from '../../lib/api';
  import { enciende } from '../../lib/avisos.svelte';
  import { sePuedeEncender, vivo } from '../../lib/vivo.svelte';
  import CabeceraEquipo from './CabeceraEquipo.svelte';
  import { eleccion } from './eleccion.svelte';
  import Mio from './Mio.svelte';

  let { perfil }: { perfil: Perfil } = $props();
  let pidiendo = $state(false);
  const preparado = $derived(Object.keys(vivo.equipos).length > 0);
  const aula = $derived(eleccion.aula(perfil));
  const equipo = $derived(eleccion.equipo(perfil));
  const porEncender = $derived(aula.equipos.filter((e) => e.usuarios.length && sePuedeEncender(vivo.de(e.id))).map((e) => e.id));
  const arrancando = $derived(aula.equipos.some((e) => vivo.de(e.id) === 'arrancando'));

  async function pulsa() {
    pidiendo = true;
    await enciende(porEncender);
    pidiendo = false;
  }
</script>

{#if preparado}
  <div class={['aula', { abierto: equipo }]}>
    {#if perfil.aulas.length > 1}
      <div class="aulas" role="group" aria-label="Aula">
        {#each perfil.aulas as a, i (a.id)}
          <button aria-pressed={a === aula} onclick={() => eleccion.ve(i)}>{a.id}</button>
        {/each}
      </div>
    {:else}
      <b>{aula.id}</b>
    {/if}
    {#if equipo}
      <button class="volver" onclick={() => eleccion.ve(perfil.aulas.indexOf(aula))}>← Volver al aula {aula.id}</button>
    {:else}
      <button class="boton" title="Enciende los equipos con alumnos asignados" disabled={pidiendo || !porEncender.length} onclick={pulsa}>
        {porEncender.length ? `Encender el aula (${porEncender.length})` : arrancando ? 'Aula arrancando…' : 'Aula encendida'}
      </button>
    {/if}
  </div>
  {#if equipo}{#key equipo}<CabeceraEquipo {equipo} />{/key}{/if}
  <div class="mios" role="group" aria-label="Tus equipos">
    {#each perfil.equipos as e (e.id)}<Mio equipo={e} />{/each}
  </div>
{/if}

<style>
  .mios, .aula { display: flex; align-items: center; gap: 0.5rem; }
  .mios { margin-left: auto; }
  .abierto { flex-direction: column; align-items: start; gap: 0.15rem; }
  .volver { min-height: 28px; padding: 0; border: 0; background: none; font-size: 0.9rem; font-weight: 620; text-decoration: underline; text-underline-offset: 3px; white-space: nowrap; }
  .aulas { display: flex; gap: 2px; padding: 3px; border: 1px solid var(--linea); border-radius: 10px; background: var(--fondo); }
  .aulas button { min-height: 36px; padding: 0 0.8rem; border: 0; border-radius: 7px; background: none; color: var(--tenue); font-weight: 700; font-stretch: 112%; transition: background-color 0.2s, color 0.2s; }
  .aulas button[aria-pressed='true'] { background: var(--tinta); color: var(--fondo); }
  .boton { padding: 0.25rem 0.9rem; font-size: 0.95rem; white-space: nowrap; }
  @media (max-width: 48rem) {
    .mios, .aula { order: 1; width: 100%; }
    .mios > :global(button) { flex: 1; }
    .aulas button { padding-inline: 0.6rem; }
    .aula .boton { flex: 1; min-width: 0; padding-inline: 0.25rem; }
  }
</style>
