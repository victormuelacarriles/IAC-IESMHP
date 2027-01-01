<script lang="ts">
  import { untrack } from 'svelte';
  import { fade } from 'svelte/transition';
  import { rapidez } from '../../lib/movimiento';
  import { vivo } from '../../lib/vivo.svelte';
  import Medidor from './Medidor.svelte';
  import Persona from './Persona.svelte';
  import { COLUMNAS, type Fila, type Tabla } from './columnas.svelte';

  let { tabla, filas, total, elegibles, elegidos, marca }: {
    tabla: Tabla;
    filas: Fila[];
    total: string[];
    elegibles: string[];
    elegidos: string[];
    marca: (id: string) => void;
  } = $props();

  let raiz: HTMLElement;
  let menu: HTMLDetailsElement;
  $effect(() => untrack(() => tabla.vigila(() => total, () => !document.hidden && raiz.checkVisibility())));
  const cierra = (e: MouseEvent) => menu.open && !menu.contains(e.target as Node) && (menu.open = false);
</script>

<svelte:window onclick={cierra} onkeydown={(e) => e.key === 'Escape' && (menu.open = false)} />

<div class="tabla" bind:this={raiz} in:fade={{ duration: rapidez(200) }}>
  <div class="mandos">
    <p role="status">{filas.length === total.length ? `${total.length} equipos` : `${filas.length} de ${total.length} equipos`}</p>
    {#if tabla.filtrada}<button class="enlace" onclick={() => (tabla.filtros = {})}>Quitar filtros</button>{/if}
    <details bind:this={menu}>
      <summary class="boton suave chico">Columnas</summary>
      <div class="menu">
        {#each COLUMNAS as c (c.id)}
          {#if c.id !== 'numero'}
            <label><input type="checkbox" checked={tabla.visibles.includes(c.id)} onchange={() => tabla.alterna(c.id)} /> {c.nombre}</label>
          {/if}
        {/each}
      </div>
    </details>
  </div>

  <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
  <div class="marco" role="region" aria-label="Tabla de equipos encendidos" tabindex="0">
    <table>
      <thead>
        <tr>
          <th class="casilla"><span class="solo-lector">Elegir</span></th>
          {#each tabla.columnas as c (c.id)}
            {const suya = $derived(tabla.orden.id === c.id)}
            <th class={c.id} aria-sort={suya ? (tabla.orden.baja ? 'descending' : 'ascending') : undefined}>
              <button title="Ordenar por {c.nombre.toLowerCase()}" onclick={() => tabla.ordena(c.id)}>
                {c.nombre}<span class="flecha" aria-hidden="true">{suya ? (tabla.orden.baja ? '▼' : '▲') : ''}</span>
              </button>
              <input type="search" aria-label="Filtrar por {c.nombre.toLowerCase()}" placeholder={c.parte ? 'Ej.: > 80' : c.bytes ? 'Ej.: < 50' : 'Filtrar'}
                title={c.parte ? 'Un texto, o «> 80» y «< 20» para el tanto por ciento' : c.bytes ? 'Un texto, o «< 50» y «> 100» para los GB' : undefined} autocomplete="off" spellcheck="false" bind:value={tabla.filtros[c.id]} />
            </th>
          {/each}
        </tr>
      </thead>
      <tbody>
        {#each filas as f (f.e.id)}
          {const id = $derived(f.e.id)}
          {const fallo = $derived(tabla.fallos[id])}
          <tr class={{ marcado: elegidos.includes(id) }}>
            <td class="casilla"><label><input type="checkbox" aria-label="Elegir {id}" checked={elegidos.includes(id)} disabled={!elegibles.includes(id)} onchange={() => marca(id)} /></label></td>
            {#each tabla.columnas as c (c.id)}
              {const texto = $derived(c.texto(f))}
              {const parte = $derived(c.parte?.(f))}
              <td class={[c.id, { mal: c.mal?.(f) }]}>
                {#if c.id === 'numero'}
                  <a href="#{id}" title="Ver {id} en detalle">{texto}</a>
                  {#if fallo}<span class="fallo" title={fallo}>sin datos</span>{/if}
                {:else if c.id === 'usuarios'}
                  {#each f.suyos as p (p.usuario)}<Persona persona={p} ajeno={false} />{/each}
                  {#each f.otros.filter((p) => p.como.length) as p (p.usuario)}<Persona persona={p} ajeno />{/each}
                  {#if vivo.equipos[id]?.aviso}<span class="tenue">No se sabe quién hay</span>{:else if !texto}<span class="tenue">Sin asignar</span>{/if}
                {:else if c.id === 'otros'}
                  {#each f.otros.filter((p) => !p.como.length) as p (p.usuario)}<Persona persona={p} ajeno />{/each}
                {:else if texto === undefined}
                  <span class="tenue">{fallo ? '—' : '…'}</span>
                {:else}
                  {texto || '—'}
                  {#if parte !== undefined}<Medidor nombre="{c.nombre} de {id}" {parte} />{/if}
                {/if}
              </td>
            {/each}
          </tr>
        {:else}
          <tr><td class="nada" colspan={tabla.columnas.length + 1}>{total.length ? 'Ningún equipo cumple los filtros.' : 'Ahora no hay ningún equipo encendido.'}</td></tr>
        {/each}
      </tbody>
    </table>
  </div>
</div>

<style>
  .tabla { width: 95vw; margin-inline: calc(50% - 47.5vw); }
  .mandos { display: flex; align-items: center; gap: 0.25rem 1rem; margin-bottom: 0.6rem; }
  .mandos p { color: var(--tenue); font-size: 0.9rem; }
  .enlace { padding: 0.25rem 0; border: 0; background: none; font-size: 0.9rem; font-weight: 620; text-decoration: underline; text-underline-offset: 3px; }
  details { position: relative; margin-left: auto; }
  summary { cursor: pointer; list-style: none; }
  summary::-webkit-details-marker { display: none; }
  .menu { position: absolute; top: calc(100% + 0.4rem); right: 0; z-index: 5; display: grid; width: max-content; max-height: 60dvh; padding: 0.5rem; overflow: auto; border: 1px solid var(--linea); border-radius: var(--radio); background: var(--panel); box-shadow: 0 10px 40px rgb(0 0 0 / 0.28); }
  .menu label { display: flex; align-items: center; gap: 0.6rem; min-height: 36px; padding: 0 0.75rem 0 0.5rem; border-radius: 6px; cursor: pointer; }
  .menu label:hover { background: var(--fondo); }
  input[type='checkbox'] { width: 1.1rem; height: 1.1rem; margin: 0; accent-color: var(--verde-vivo); cursor: inherit; }

  /* Se desplaza por dentro: así la cabecera y el número quedan siempre a la vista. */
  .marco { max-height: max(20rem, calc(100dvh - 15rem)); overflow: auto; border: 1px solid var(--linea); border-radius: 14px; background: var(--panel); }
  table { width: 100%; border-collapse: separate; border-spacing: 0; font-size: 0.9rem; line-height: 1.35; font-variant-numeric: tabular-nums; }
  th, td { padding: 0.5rem 0.75rem; border-bottom: 1px solid var(--linea); background: var(--panel); text-align: left; vertical-align: top; }
  tbody tr:last-child td { border-bottom: 0; }
  tbody tr:hover td, .marcado td { background: var(--fondo); }
  th { position: sticky; top: 0; z-index: 2; padding-block: 0.6rem; }
  th button { display: flex; gap: 0.35rem; padding: 0; border: 0; background: none; font-weight: 700; white-space: nowrap; }
  th button:hover { text-decoration: underline; text-underline-offset: 3px; }
  .flecha { width: 0.8em; font-size: 0.75em; line-height: 1.8; }
  th input { width: 100%; min-width: 5rem; min-height: 32px; margin-top: 0.35rem; padding: 0 0.5rem; border: 1px solid var(--linea); border-radius: 6px; background: var(--fondo); font-size: 0.85rem; font-weight: 400; }
  td { white-space: pre-line; }
  .casilla { width: 2.5rem; padding-right: 0; }
  .casilla label { display: block; cursor: pointer; }
  .numero { position: sticky; left: 0; z-index: 1; width: 1%; }
  .numero input { min-width: 4.5rem; }
  th.numero { z-index: 3; }
  .numero a { font-size: 1.05rem; font-weight: 750; font-stretch: 112%; color: inherit; text-underline-offset: 3px; }
  .ip, .estado, .encendido, .nucleo { white-space: nowrap; }
  .vram { min-width: 10rem; }
  td.vram { white-space: pre; }
  .memoria, .cpu, .raiz, .home, .datos { min-width: 9.5rem; white-space: nowrap; }
  .procesador, .grafica, .so { min-width: 10rem; }
  .vmware, .virtualbox, .vscode, .flatpak { white-space: nowrap; }
  .mal { color: var(--rojo); font-weight: 620; }
  .avisos { min-width: 18rem; }
  .tenue, .nada { color: var(--tenue); }
  .nada { padding: 2rem; text-align: center; }
  .fallo { display: block; color: var(--rojo); font-size: 0.8rem; white-space: nowrap; }
</style>
