<script lang="ts">
  import { flip } from 'svelte/animate';
  import { fade, fly, scale } from 'svelte/transition';
  import { SvelteSet } from 'svelte/reactivity';
  import type { Equipo, Perfil } from '../../lib/api';
  import { enciende } from '../../lib/avisos.svelte';
  import { rapidez } from '../../lib/movimiento';
  import { sePuedeEncender, vivo } from '../../lib/vivo.svelte';
  import Pantalla from './Pantalla.svelte';

  let { perfil }: { perfil: Perfil } = $props();

  const FILTROS = [
    { id: 'todos', texto: 'Todos', vale: () => true },
    { id: 'apagados', texto: 'Apagados', vale: (e: Equipo) => vivo.de(e.id) === 'apagado' },
    { id: 'arrancando', texto: 'Arrancando', vale: (e: Equipo) => vivo.de(e.id) === 'arrancando' },
    { id: 'encendidos', texto: 'Encendidos', vale: (e: Equipo) => ['encendido', 'listo'].includes(vivo.de(e.id) ?? '') },
    { id: 'fallos', texto: 'No arrancan', vale: (e: Equipo) => vivo.de(e.id) === 'fallo' },
  ];

  let cual = $state(0);
  let filtro = $state('todos');
  let pidiendo = $state(false);
  const marcados = new SvelteSet<string>();

  const aula = $derived(perfil.aulas[cual]!);
  const mezcla = $derived(aula.equipos.some((e) => e.real) && aula.equipos.some((e) => !e.real));
  const propios = $derived(new Set(perfil.equipos.map((e) => e.id)));
  const visibles = $derived(aula.equipos.filter(FILTROS.find((f) => f.id === filtro)!.vale));
  const cuantos = $derived(Object.fromEntries(FILTROS.map((f) => [f.id, aula.equipos.filter(f.vale).length])));
  const libres = $derived(new Set(aula.equipos.filter((e) => sePuedeEncender(vivo.de(e.id))).map((e) => e.id)));
  const porEncender = $derived(aula.equipos.filter((e) => e.usuarios.length && libres.has(e.id)).map((e) => e.id));
  const elegidos = $derived([...libres].filter((id) => marcados.has(id)));

  function cambiaAula(i: number) {
    cual = i;
    filtro = 'todos';
    marcados.clear();
  }
  function marca(id: string) {
    if (!marcados.delete(id)) marcados.add(id);
  }
  async function pulsa(equipos: string[]) {
    pidiendo = true;
    if (await enciende(equipos)) equipos.forEach((e) => marcados.delete(e));
    pidiendo = false;
  }
</script>

<section aria-labelledby="titulo-aula">
  <div class="cabeza">
    {#if perfil.aulas.length > 1}
      <h2 id="titulo-aula" class="solo-lector">Aula {aula.id}</h2>
      <div class="aulas" role="group" aria-label="Aula">
        {#each perfil.aulas as a, i (a.id)}
          <button aria-pressed={i === cual} onclick={() => cambiaAula(i)}>{a.id}</button>
        {/each}
      </div>
    {:else}
      <h2 id="titulo-aula">Aula {aula.id}</h2>
    {/if}
    <button class="boton" disabled={pidiendo || !porEncender.length} onclick={() => pulsa(porEncender)}>
      {porEncender.length ? `Encender el aula (${porEncender.length})` : cuantos.arrancando ? 'Aula arrancando…' : 'Aula encendida'}
    </button>
  </div>
  <p class="explica">«Encender el aula» enciende los equipos con alumnos asignados. Para los demás, pulsa su pantalla y elígelos.</p>

  <div class="filtros" role="group" aria-label="Filtrar por estado">
    {#each FILTROS as f (f.id)}
      <button aria-pressed={f.id === filtro} disabled={!cuantos[f.id] && f.id !== filtro} onclick={() => (filtro = f.id)}>
        {f.texto} <b>{cuantos[f.id]}</b>
      </button>
    {/each}
  </div>

  {#key aula.id}
    <ul in:fade={{ duration: rapidez(200) }}>
      {#each visibles as e (e.id)}
        <li animate:flip={{ duration: rapidez(350) }} in:scale={{ start: 0.9, duration: rapidez(220) }} out:scale={{ start: 0.9, duration: rapidez(140) }}>
          <label class={{ libre: libres.has(e.id), marcado: elegidos.includes(e.id) }}>
            <input type="checkbox" class="solo-lector" checked={marcados.has(e.id)} disabled={!libres.has(e.id)} onchange={() => marca(e.id)} />
            <span class="solo-lector">Elegir {e.id}:</span>
            <Pantalla id={e.id} tiempos={e.tiempos} rotulo={e.id.split('-')[1] ?? e.id} />
            <span class="tic" aria-hidden="true"></span>
          </label>
          <div class="quien">
            {#if mezcla && e.real}<p class="tuyo">Equipo real</p>{/if}
            {#if propios.has(e.id)}<p class="tuyo">Tu equipo</p>{/if}
            {#each e.usuarios.filter((u) => u.usuario !== perfil.usuario) as u (u.usuario)}
              <p title="{u.nombre} ({u.usuario})">{u.nombre}</p>
            {:else}
              {#if !propios.has(e.id)}<p class="nadie">Sin asignar</p>{/if}
            {/each}
          </div>
        </li>
      {/each}
    </ul>
  {/key}
  {#if !visibles.length}<p class="vacio">Ahora no hay ningún equipo así.</p>{/if}
</section>

{#if elegidos.length}
  <div class="barra" transition:fly={{ y: 80, duration: rapidez(260) }}>
    <button class="boton" disabled={pidiendo} onclick={() => pulsa(elegidos)}>
      {elegidos.length === 1 ? `Encender ${elegidos[0]}` : `Encender ${elegidos.length} equipos`}
    </button>
    <button class="boton suave" onclick={() => marcados.clear()}>Quitar selección</button>
  </div>
{/if}

<style>
  .cabeza { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 0.75rem 1.5rem; }
  h2 { font-size: 1.5rem; }
  .aulas { display: flex; gap: 0.25rem; padding: 4px; border: 1px solid var(--linea); border-radius: 12px; background: var(--panel); }
  .aulas button { min-height: 44px; padding: 0 1.25rem; border: 0; border-radius: 8px; background: none; color: var(--tenue); font-size: 1.15rem; font-weight: 700; font-stretch: 112%; transition: background-color 0.2s, color 0.2s; }
  .aulas button[aria-pressed='true'] { background: var(--tinta); color: var(--fondo); }
  .explica { margin-top: 0.6rem; color: var(--tenue); font-size: 0.925rem; }
  .filtros { display: flex; flex-wrap: wrap; gap: 0.4rem; margin: 1.25rem 0 1rem; }
  .filtros button { min-height: 36px; padding: 0 0.8rem; border: 1px solid var(--linea); border-radius: 99px; background: none; font-size: 0.9rem; transition: background-color 0.2s, border-color 0.2s; }
  .filtros button[aria-pressed='true'] { background: var(--panel); border-color: var(--tinta); }
  .filtros button:disabled { color: var(--tenue); cursor: default; }
  .filtros b { font-variant-numeric: tabular-nums; }

  ul { display: grid; grid-template-columns: repeat(auto-fill, minmax(9.5rem, 1fr)); gap: 1.25rem 0.9rem; }
  li { min-width: 0; }
  label { position: relative; display: block; border-radius: var(--radio); font-size: 0.95rem; transition: transform 0.25s var(--suave), box-shadow 0.2s; }
  label.libre { cursor: pointer; }
  label.libre:hover { transform: translateY(-3px); }
  label:has(:focus-visible) { outline: 3px solid var(--foco); outline-offset: 3px; }
  label.marcado { box-shadow: 0 0 0 3px var(--fondo), 0 0 0 6px var(--verde-vivo); }
  .tic { position: absolute; top: 0.6rem; right: 0.6rem; width: 1.35rem; height: 1.35rem; border: 2px solid var(--apagado); border-radius: 6px; opacity: 0; transition: opacity 0.15s, background-color 0.15s; }
  label.libre .tic { opacity: 0.55; }
  label.libre:hover .tic { opacity: 1; }
  label.marcado .tic { opacity: 1; border-color: var(--verde-vivo); background: var(--verde-vivo); }
  label.marcado .tic::after { content: ''; position: absolute; top: 0.12rem; left: 0.36rem; width: 0.38rem; height: 0.72rem; border: solid #fff; border-width: 0 2.5px 2.5px 0; transform: rotate(42deg); }
  .quien { padding: 0.45rem 0.15rem 0; font-size: 0.85rem; line-height: 1.35; }
  .quien p { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .tuyo { font-weight: 700; }
  .nadie, .vacio { color: var(--tenue); }
  .barra { position: fixed; bottom: 1rem; left: 50%; z-index: 10; display: flex; flex-wrap: wrap; justify-content: center; gap: 0.5rem; width: max-content; max-width: calc(100vw - 2rem); padding: 0.6rem; border: 1px solid var(--linea); border-radius: 14px; background: var(--panel); box-shadow: 0 10px 40px rgb(0 0 0 / 0.28); translate: -50% 0; }
</style>
