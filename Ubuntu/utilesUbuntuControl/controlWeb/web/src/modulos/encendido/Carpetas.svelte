<script lang="ts">
  import { fly } from 'svelte/transition';
  import { api, type Carpeta } from '../../lib/api';
  import { rapidez } from '../../lib/movimiento';
  import { porcentaje, tamano, uso } from '../../lib/texto';

  import BorraPerfil from './BorraPerfil.svelte';

  /** Panel lateral con lo que ocupa cada carpeta de un usuario en un equipo. «borrable»: se ofrece borrar su perfil. */
  let { equipo, usuario, nombre, borrable = false, enLista = true, conSesion = false, alBorrar, alCerrar }: {
    equipo: string;
    usuario: string;
    nombre: string;
    borrable?: boolean;
    enLista?: boolean;
    conSesion?: boolean;
    alBorrar: (usuario: string) => void;
    alCerrar: () => void;
  } = $props();
  let borrando = $state(false);
  let tam = $state<number>();
  let reciente = $state<number | null>(null);
  const cuenta = $derived(api.carpetas(equipo, usuario));
  $effect(() => void cuenta.then((c) => ([tam, reciente] = [c.tam, c.reciente]), () => {}));
  const acerca = (panel: HTMLElement) => panel.scrollIntoView({ block: 'nearest', behavior: rapidez(1) ? 'smooth' : 'auto' });
</script>

{#snippet fila(nombre: string, tam: number, total: number, clase = '')}
  <span class="nombre {clase}" title={nombre}>{nombre}</span>
  <span class="tam">{tamano(tam)}</span>
  <span class="parte" title={porcentaje((100 * tam) / (total || 1))} style:--parte={tam / (total || 1)}></span>
{/snippet}

{#snippet rama(c: Carpeta, total: number)}
  <ul>
    {#each c.hijas as h (h.nombre)}
      <li>
        {#if h.hijas.length}
          <details><summary>{@render fila(h.nombre, h.tam, total)}</summary>{@render rama(h, total)}</details>
        {:else}
          <div class="hoja">{@render fila(h.nombre, h.tam, total)}</div>
        {/if}
      </li>
    {/each}
    {#if c.otras && c.tam_otras}<li><div class="hoja">{@render fila(c.otras === 1 ? 'Otra carpeta' : `Otras ${c.otras} carpetas`, c.tam_otras, total, 'resto')}</div></li>{/if}
    {#if c.sueltos >= 2 ** 20}<li><div class="hoja">{@render fila('Archivos sueltos', c.sueltos, total, 'resto')}</div></li>{/if}
  </ul>
{/snippet}

<aside aria-labelledby="titulo-carpetas" {@attach acerca} in:fly={{ x: 40, duration: rapidez(250) }}>
  <header>
    <div>
      <h2 id="titulo-carpetas">Carpetas de {nombre || usuario}</h2>
      {#if nombre}<p>{usuario}</p>{/if}
    </div>
    <button class="boton suave chico" onclick={alCerrar}>Cerrar</button>
  </header>
  {#await cuenta}
    <p role="status">Sumando lo que ocupa cada carpeta. Si tiene muchos archivos puede tardar hasta un minuto.</p>
  {:then c}
    <p class="total"><b>{tamano(c.tam)}</b> en total</p>
    {#if c.reciente}
      {const u = uso(c.reciente)}
      <p class="uso">Archivo más reciente: {u.fecha} (<b>{u.sin}</b>)</p>
    {:else if c.reciente === 0}
      <p class="uso">No tiene ningún archivo.</p>
    {/if}
    {@render rama(c, c.tam)}
    <p>Es lo que ocupa en disco, ya comprimido.</p>
  {:catch e}
    <p class="malo" role="alert">{(e as Error).message}</p>
  {/await}
  {#if borrable}
    <div class="borrar">
      <button class="boton peligro chico" disabled={conSesion} onclick={() => (borrando = true)}>Borrar perfil</button>
      {#if conSesion}<p>No se puede mientras tenga la sesión abierta.</p>{/if}
    </div>
  {/if}
</aside>
{#if borrando}<BorraPerfil {equipo} {usuario} {nombre} {enLista} {tam} {reciente} {alBorrar} alCerrar={() => (borrando = false)} />{/if}

<style>
  aside { align-self: start; min-width: 0; padding: 1rem 1.25rem 1.25rem; border: 1px solid var(--linea); border-radius: 14px; background: var(--fondo); font-variant-numeric: tabular-nums; }
  header { display: flex; justify-content: space-between; align-items: start; gap: 1rem; margin-bottom: 0.6rem; }
  h2 { font-size: 1rem; }
  p { color: var(--tenue); font-size: 0.875rem; }
  .uso { margin-bottom: 0.75rem; }
  .uso b { color: var(--tinta); font-weight: 620; }
  .total { color: var(--tinta); font-size: 1rem; }
  .malo { color: var(--rojo); font-weight: 620; }
  .borrar { display: grid; justify-items: start; gap: 0.4rem; margin-top: 1rem; padding-top: 1rem; border-top: 1px solid var(--linea); }
  ul { margin-bottom: 0.75rem; }
  ul ul { margin: 0 0 0.25rem 1.1rem; }
  summary, .hoja { position: relative; display: grid; grid-template-columns: 1fr auto; gap: 0 0.75rem; padding: 0.3rem 0 0.3rem 1.1rem; font-size: 0.9rem; }
  summary { border-radius: 6px; cursor: pointer; list-style: none; }
  summary::-webkit-details-marker { display: none; }
  summary::before { content: ''; position: absolute; top: 0.72rem; left: 0.15rem; width: 0.4rem; height: 0.4rem; border: solid var(--tenue); border-width: 0 2px 2px 0; rotate: -45deg; transition: rotate 0.2s var(--suave); }
  details[open] > summary::before { rotate: 45deg; }
  summary:hover .nombre { text-decoration: underline; text-underline-offset: 3px; }
  .nombre { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .resto { color: var(--tenue); }
  .tam { font-weight: 620; }
  .parte { position: relative; grid-column: 1 / -1; height: 4px; margin-top: 0.15rem; overflow: hidden; border-radius: 99px; background: color-mix(in srgb, var(--serie-1) 16%, var(--fondo)); }
  .parte::after { content: ''; position: absolute; inset: 0; border-radius: 99px; background: var(--serie-1); transform: translateX(calc((var(--parte) - 1) * 100%)); }
</style>
