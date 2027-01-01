<script lang="ts">
  import type { Perfil } from '../../lib/api';
  import { sePuedeApagar, vivo } from '../../lib/vivo.svelte';
  import Aula from './Aula.svelte';
  import { eleccion } from './eleccion.svelte';
  import Ficha from './Ficha.svelte';
  import MiEquipo from './MiEquipo.svelte';

  let { perfil }: { perfil: Perfil } = $props();
  const preparado = $derived(Object.keys(vivo.equipos).length > 0);
  const aula = $derived(eleccion.aula(perfil));
  const equipo = $derived(eleccion.equipo(perfil));
</script>

{#if !preparado}
  <p>Consultando el estado de los equipos…</p>
{:else if perfil.profesor}
  {#if equipo}
    {#key equipo}<Ficha {equipo} />{/key}
  {/if}
  <!-- Oculta y no quitada: al volver siguen el filtro y lo elegido. -->
  <div hidden={!!equipo}>{#key aula}<Aula {aula} />{/key}</div>
{:else}
  {#each perfil.equipos as e (e.id)}
    <MiEquipo equipo={e} />
    {#if sePuedeApagar(vivo.de(e.id))}<Ficha equipo={{ ...e, usuarios: [perfil] }} propia />{/if}
  {/each}
{/if}
