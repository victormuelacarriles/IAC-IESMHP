<script lang="ts">
  import type { Perfil } from '../../lib/api';
  import { vivo } from '../../lib/vivo.svelte';
  import Aula from './Aula.svelte';
  import MiEquipo from './MiEquipo.svelte';

  let { perfil }: { perfil: Perfil } = $props();
  const preparado = $derived(Object.keys(vivo.equipos).length > 0);
</script>

{#if !preparado}
  <p>Consultando el estado de los equipos…</p>
{:else if perfil.profesor}
  <h1 class="solo-lector">Equipos</h1>
  <section class="mios" aria-label="Tus equipos">
    {#each perfil.equipos as e (e.id)}<MiEquipo equipo={e} tiempos={perfil.tiempos} compacto />{/each}
  </section>
  <Aula {perfil} />
{:else}
  {#each perfil.equipos as e (e.id)}<MiEquipo equipo={e} tiempos={perfil.tiempos} />{/each}
{/if}

<style>
  .mios { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 24rem), 1fr)); gap: 1rem; margin-bottom: 2.5rem; }
</style>
