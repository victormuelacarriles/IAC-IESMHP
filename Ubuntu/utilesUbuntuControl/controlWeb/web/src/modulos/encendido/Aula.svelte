<script lang="ts">
  import { flip } from 'svelte/animate';
  import { fade, fly, scale } from 'svelte/transition';
  import { SvelteSet } from 'svelte/reactivity';
  import type { Conectado, Equipo } from '../../lib/api';
  import { enciende } from '../../lib/avisos.svelte';
  import { rapidez } from '../../lib/movimiento';
  import { cuando } from '../../lib/texto';
  import { sePuedeApagar, sePuedeEncender, TEXTO, vivo } from '../../lib/vivo.svelte';
  import Apagar from './Apagar.svelte';
  import Pantalla from './Pantalla.svelte';
  import Persona from './Persona.svelte';
  import TablaEquipos from './Tabla.svelte';
  import { Tabla } from './columnas.svelte';

  let { aula }: { aula: { id: string; equipos: Equipo[] } } = $props();

  const FILTROS = [
    { id: 'todos', texto: 'Todos', vale: () => true },
    { id: 'apagados', texto: 'Apagados', vale: (e: Equipo) => vivo.de(e.id) === 'apagado' },
    { id: 'arrancando', texto: 'Arrancando', vale: (e: Equipo) => vivo.de(e.id) === 'arrancando' },
    { id: 'encendidos', texto: 'Encendidos', vale: (e: Equipo) => ['encendido', 'listo', 'apagando', 'reiniciando'].includes(vivo.de(e.id) ?? '') },
    { id: 'fallos', texto: 'No arrancan', vale: (e: Equipo) => vivo.de(e.id) === 'fallo' },
  ];

  let filtro = $state('todos');
  let conTabla = $state(false);
  const tabla = new Tabla();
  let pidiendo = $state(false);
  let porApagar = $state<string[]>([]);
  const marcados = new SvelteSet<string>();

  const mezcla = $derived(aula.equipos.some((e) => e.real) && aula.equipos.some((e) => !e.real));
  const visibles = $derived(aula.equipos.filter(FILTROS.find((f) => f.id === filtro)!.vale));
  const cuantos = $derived(Object.fromEntries(FILTROS.map((f) => [f.id, aula.equipos.filter(f.vale).length])));
  const elegible = (id: string) => sePuedeEncender(vivo.de(id)) || sePuedeApagar(vivo.de(id));
  const enTabla = $derived(conTabla && filtro === 'encendidos');
  const filas = $derived(enTabla ? tabla.filas(visibles, personas) : []);
  /** Lo que marca «Elegir todos»: en la tabla, solo lo que pasa sus filtros. */
  const aLaVista = $derived((enTabla ? filas.map((f) => f.e.id) : visibles.map((e) => e.id)).filter(elegible));
  const elegidos = $derived(aula.equipos.map((e) => e.id).filter((id) => marcados.has(id) && elegible(id)));
  const apagados = $derived(elegidos.filter((id) => sePuedeEncender(vivo.de(id))));
  const encendidos = $derived(elegidos.filter((id) => sePuedeApagar(vivo.de(id))));
  const cuales = (ids: string[]) => (ids.length === 1 ? ids[0] : `${ids.length} equipos`);

  function marca(id: string) {
    if (!marcados.delete(id)) marcados.add(id);
  }
  async function pulsa(equipos: string[]) {
    pidiendo = true;
    if (await enciende(equipos)) equipos.forEach((e) => marcados.delete(e));
    pidiendo = false;
  }

  /** Los asignados al equipo y, aparte, los demás que tienen sesión o perfil en él. */
  function personas(e: Equipo): { suyos: Conectado[]; otros: Conectado[] } {
    const hay = vivo.equipos[e.id]?.gente ?? [];
    return {
      suyos: e.usuarios.map((u) => ({ ...u, como: hay.find((h) => h.usuario === u.usuario)?.como ?? [] })),
      otros: hay.filter((h) => !e.usuarios.some((u) => u.usuario === h.usuario)).sort((a, b) => b.como.length - a.como.length),
    };
  }
</script>

<section aria-labelledby="titulo-aula">
  <h1 id="titulo-aula" class="solo-lector">Aula {aula.id}</h1>
  <div class="filtros" role="group" aria-label="Filtrar por estado">
    {#each FILTROS as f (f.id)}
      <button aria-pressed={f.id === filtro} disabled={!cuantos[f.id] && f.id !== filtro} onclick={() => (filtro = f.id)}>
        {f.texto} <b>{cuantos[f.id]}</b>
      </button>
    {/each}
    {#if filtro === 'encendidos'}
      <label class="modo"><input type="checkbox" role="switch" bind:checked={conTabla} /><span class="palanca" aria-hidden="true"></span>Modo tabla</label>
    {/if}
    <button class="todos" disabled={!aLaVista.length} onclick={() => aLaVista.forEach((id) => marcados.add(id))}>Elegir todos</button>
  </div>

  {#if enTabla}
    <TablaEquipos {tabla} {filas} total={visibles.map((e) => e.id)} elegibles={visibles.map((e) => e.id).filter(elegible)} {elegidos} {marca} />
  {:else}
    <ul in:fade={{ duration: rapidez(200) }}>
      {#each visibles as e (e.id)}
        {const quien = $derived(personas(e))}
        {const aviso = $derived(vivo.equipos[e.id]?.aviso)}
        {const fallido = $derived(sePuedeEncender(vivo.de(e.id)) ? vivo.equipos[e.id]?.fallido : undefined)}
        {const encendido = $derived(sePuedeApagar(vivo.de(e.id)))}
        <li animate:flip={{ duration: rapidez(350) }} in:scale={{ start: 0.9, duration: rapidez(220) }} out:scale={{ start: 0.9, duration: rapidez(140) }}>
          <div class={['tarjeta', { libre: elegible(e.id), marcado: elegidos.includes(e.id) }]}>
            <Pantalla equipo={e} rotulo={e.id.split('-')[1] ?? e.id} />
            {#if encendido}<a class="abrir" href="#{e.id}" title="Ver {e.id} en detalle" aria-label="Ver {e.id} en detalle"></a>{/if}
            <!-- Encendido, pulsar la tarjeta abre su ficha y se elige con la casilla; apagado, vale toda la tarjeta. -->
            <label class={{ esquina: encendido }} title={encendido ? `Elegir ${e.id}` : undefined}>
              <input type="checkbox" class="solo-lector" checked={marcados.has(e.id)} disabled={!elegible(e.id)} onchange={() => marca(e.id)} />
              <span class="solo-lector">Elegir {e.id}: {TEXTO[vivo.de(e.id) ?? 'apagado']}</span>
              <span class="tic" aria-hidden="true"></span>
            </label>
          </div>
          <div class="quien">
            {#if fallido}<p class="fallido" title="Último intento de encenderlo: no respondió">Falló {cuando(fallido.cuando)}{fallido.veces > 1 ? ` (${fallido.veces} veces seguidas)` : ''}</p>{/if}
            {#if mezcla && e.real}<p class="real">Equipo real</p>{/if}
            {#each quien.suyos as p (p.usuario)}<Persona persona={p} ajeno={false} />{:else}<p class="nadie">Sin asignar</p>{/each}
            {#each quien.otros as p (p.usuario)}<Persona persona={p} ajeno />{/each}
            {#if aviso}<p class="nadie aviso">No se sabe quién hay: {aviso}</p>{/if}
          </div>
        </li>
      {/each}
    </ul>
    {#if !visibles.length}<p class="vacio">Ahora no hay ningún equipo así.</p>{/if}
  {/if}
  <p class="leyenda"><span class="conectado">Conectado</span> <i>No conectado</i> <span class="ajeno conectado">No es de ese equipo</span></p>
</section>

{#if elegidos.length}
  <div class="barra" transition:fly={{ y: 80, duration: rapidez(260) }}>
    {#if apagados.length}<button class="boton" disabled={pidiendo} onclick={() => pulsa(apagados)}>Encender {cuales(apagados)}</button>{/if}
    {#if encendidos.length}<button class="boton peligro" onclick={() => (porApagar = encendidos)}>Apagar {cuales(encendidos)}</button>{/if}
    <button class="boton suave" onclick={() => marcados.clear()}>Quitar selección</button>
  </div>
{/if}
{#if porApagar.length}<Apagar equipos={porApagar} alApagar={(ids) => ids.forEach((e) => marcados.delete(e))} alCerrar={() => (porApagar = [])} />{/if}

<style>
  .filtros { display: flex; flex-wrap: wrap; gap: 0.4rem; margin-bottom: 0.9rem; }
  .filtros button { min-height: 36px; padding: 0 0.8rem; border: 1px solid var(--linea); border-radius: 99px; background: none; font-size: 0.9rem; transition: background-color 0.2s, border-color 0.2s; }
  .filtros button[aria-pressed='true'] { background: var(--panel); border-color: var(--tinta); }
  .filtros button:disabled { color: var(--tenue); cursor: default; }
  .filtros .todos { margin-left: auto; border-color: transparent; font-weight: 620; text-decoration: underline; text-underline-offset: 3px; }
  .modo { position: relative; display: flex; align-items: center; gap: 0.5rem; min-height: 36px; margin-left: 0.5rem; font-size: 0.9rem; font-weight: 620; cursor: pointer; }
  .modo input { position: absolute; width: 2.3rem; height: 1.3rem; margin: 0; opacity: 0; cursor: inherit; }
  .palanca { width: 2.3rem; height: 1.3rem; padding: 3px; border-radius: 99px; background: var(--tenue); transition: background-color 0.2s; }
  .palanca::after { content: ''; display: block; width: calc(1.3rem - 6px); height: 100%; border-radius: 50%; background: #fff; transition: translate 0.2s var(--suave); }
  .modo input:checked + .palanca { background: var(--verde-vivo); }
  .modo input:checked + .palanca::after { translate: 1rem; }
  .modo input:focus-visible + .palanca { outline: 3px solid var(--foco); outline-offset: 2px; }
  .filtros b { font-variant-numeric: tabular-nums; }

  ul { display: grid; grid-template-columns: repeat(auto-fill, minmax(9.5rem, 1fr)); gap: 1.25rem 0.9rem; }
  li { min-width: 0; }
  .tarjeta { position: relative; border-radius: var(--radio); font-size: 0.95rem; transition: transform 0.25s var(--suave), box-shadow 0.2s; }
  .libre:hover { transform: translateY(-3px); }
  .abrir, .tarjeta label { position: absolute; inset: 0; border-radius: var(--radio); }
  .tarjeta label.esquina { bottom: auto; left: auto; width: 44px; height: 44px; }
  .libre label { cursor: pointer; }
  .abrir:focus-visible, .tarjeta label:has(:focus-visible) { outline: 3px solid var(--foco); outline-offset: 3px; }
  .marcado { box-shadow: 0 0 0 3px var(--fondo), 0 0 0 6px var(--verde-vivo); }
  .tic { position: absolute; top: 0.6rem; right: 0.6rem; width: 1.55rem; height: 1.55rem; border: 2px solid rgb(255 255 255 / 0.75); border-radius: 6px; opacity: 0; transition: opacity 0.15s, background-color 0.15s; }
  .libre .tic { opacity: 0.55; }
  .libre label:hover .tic { opacity: 1; }
  .marcado .tic { opacity: 1; border-color: var(--verde-vivo); background: var(--verde-vivo); }
  .marcado .tic::after { content: ''; position: absolute; top: 0.2rem; left: 0.45rem; width: 0.38rem; height: 0.72rem; border: solid #fff; border-width: 0 2.5px 2.5px 0; transform: rotate(42deg); }
  .quien { padding: 0.45rem 0.15rem 0; font-size: 0.85rem; line-height: 1.35; }
  .quien p, .leyenda { color: var(--tenue); }
  .leyenda { font-style: italic; }
  .leyenda .conectado { color: var(--tinta); font-style: normal; font-weight: 700; text-decoration: underline; text-underline-offset: 2px; }
  .leyenda .ajeno { color: var(--rojo); }
  .quien .fallido { color: var(--tinta); font-weight: 620; }
  .real { font-weight: 700; }
  .vacio { color: var(--tenue); }
  .leyenda { display: flex; flex-wrap: wrap; gap: 0.25rem 1.25rem; margin-top: 1.5rem; font-size: 0.85rem; }
  .barra { position: fixed; bottom: 1rem; left: 50%; z-index: 10; display: flex; flex-wrap: wrap; justify-content: center; gap: 0.5rem; width: max-content; max-width: calc(100vw - 2rem); padding: 0.6rem; border: 1px solid var(--linea); border-radius: 14px; background: var(--panel); box-shadow: 0 10px 40px rgb(0 0 0 / 0.28); translate: -50% 0; }
</style>
