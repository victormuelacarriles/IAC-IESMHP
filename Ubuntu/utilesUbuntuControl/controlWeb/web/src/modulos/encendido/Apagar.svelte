<script lang="ts">
  import type { Conectado } from '../../lib/api';
  import { apaga } from '../../lib/avisos.svelte';
  import { COMO, vivo } from '../../lib/vivo.svelte';

  let { equipos, reiniciar = false, alApagar, alCerrar }: {
    equipos: string[];
    reiniciar?: boolean;
    alApagar?: (ids: string[]) => void;
    alCerrar: () => void;
  } = $props();

  // svelte-ignore state_referenced_locally
  let quedan = $state(equipos);
  let segun = $state<Record<string, Conectado[]>>({}); // lo que ha encontrado el servidor al ir a apagar
  let impedidos = $state<Record<string, string>>({}); // equipo -> programa que lo impide; se puede seguir
  let pidiendo = $state(false);

  const accion = $derived(reiniciar ? 'Reiniciar' : 'Apagar');
  const ocupados = $derived(
    quedan
      .map((id) => ({ id, gente: segun[id] ?? (vivo.equipos[id]?.gente ?? []).filter((g) => g.como.length) }))
      .filter((o) => o.gente.length),
  );
  const bloqueados = $derived(quedan.filter((id) => impedidos[id]));
  const libres = $derived(quedan.filter((id) => !impedidos[id] && !ocupados.some((o) => o.id === id)));
  const sinDatos = $derived(quedan.filter((id) => !segun[id] && !impedidos[id] && !vivo.equipos[id]?.gente));
  const cuantos = (ids: string[]) => (ids.length === 1 ? ids[0]! : `${ids.length} equipos`);

  async function pulsa(ids: string[]) {
    pidiendo = true;
    const avisados = Object.fromEntries(ocupados.filter((o) => ids.includes(o.id)).map((o) => [o.id, o.gente.map((g) => g.usuario)]));
    const r = await apaga(ids, avisados, reiniciar, ids.filter((id) => impedidos[id]));
    pidiendo = false;
    if (!r) return alCerrar();
    alApagar?.(r.apagando);
    // Se vuelve a preguntar si había alguien que no salía en la lista o si un programa lo impide.
    const frenados = Object.entries(r.fallidos).filter(([, f]) => f.forzable).map(([id, f]) => [id, f.motivo]);
    if (!frenados.length && !Object.keys(r.ocupados).length) return alCerrar();
    segun = { ...segun, ...r.ocupados };
    impedidos = { ...impedidos, ...Object.fromEntries(frenados) };
    quedan = [...Object.keys(r.ocupados), ...frenados.map(([id]) => id!)];
  }
  function abre(d: HTMLDialogElement) {
    d.showModal();
  }
</script>

<dialog {@attach abre} onclose={alCerrar} aria-labelledby="titulo-apagar">
  <h2 id="titulo-apagar">¿{accion} {cuantos(quedan)}?</h2>
  {#if bloqueados.length}
    <p>No se ha podido: un programa lo impide. Si sigues, se cerrará a la fuerza y puede perderse lo que esté haciendo.</p>
    <ul>{#each bloqueados as id (id)}<li><b>{id}</b><p>{impedidos[id]}</p></li>{/each}</ul>
  {/if}
  {#if ocupados.length}
    <p>{Object.keys(segun).length ? `No se ha podido: hay` : 'Hay'} gente con la sesión abierta. Si sigues, perderá lo que no haya guardado.</p>
    <ul>
      {#each ocupados as o (o.id)}
        <li>
          <b>{o.id}</b>
          {#each o.gente as g (g.usuario)}
            <p>{g.nombre ? `${g.nombre} (${g.usuario})` : g.usuario}, {g.como.map((c) => COMO[c] ?? c).join(' y ')}</p>
          {/each}
        </li>
      {/each}
    </ul>
  {:else if !sinDatos.length && !bloqueados.length}
    <p>No hay nadie con la sesión abierta.</p>
  {/if}
  {#if sinDatos.length}
    <p>No se sabe si hay alguien en {sinDatos.join(', ')}. Se comprueba antes de {accion.toLowerCase()}.</p>
  {/if}
  <div class="botones">
    <button class="boton peligro" disabled={pidiendo} onclick={() => pulsa(quedan)}>
      {pidiendo ? 'Enviando la orden…' : `${accion} ${cuantos(quedan)}${bloqueados.length ? ' de todas formas' : ocupados.length ? ' igualmente' : ''}`}
    </button>
    {#if libres.length && libres.length < quedan.length}
      <button class="boton" disabled={pidiendo} onclick={() => pulsa(libres)}>{accion} solo {libres.length === 1 ? libres[0] : `los ${libres.length} sin nadie`}</button>
    {/if}
    <!-- svelte-ignore a11y_autofocus -->
    <button class="boton suave" autofocus disabled={pidiendo} onclick={alCerrar}>Cancelar</button>
  </div>
</dialog>

<style>
  ul { display: grid; gap: 0.6rem; max-height: 40dvh; margin-top: 0.75rem; overflow: auto; }
  li p { margin: 0; font-size: 0.95rem; }
  li p::first-letter { text-transform: uppercase; }
</style>
