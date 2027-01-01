<script lang="ts">
  import { api, type Conectado, type Detalle, type Equipo } from '../../lib/api';
  import { cuando, hace, porcentaje, tamano, veces } from '../../lib/texto';
  import { COMO, sePuedeApagar, sePuedeEncender, vivo } from '../../lib/vivo.svelte';
  import Carpetas from './Carpetas.svelte';
  import { eleccion } from './eleccion.svelte';
  import Medidor from './Medidor.svelte';
  import Persona from './Persona.svelte';

  /** «propia»: la ve un alumno, en su equipo. De los demás usuarios solo le llega cuántos hay. */
  let { equipo, propia = false }: { equipo: Equipo; propia?: boolean } = $props();

  const CADA = $derived(propia ? 10_000 : 5000); // ms entre preguntas
  const COMPLETA = 30_000; // ms: lo que cambia despacio (discos, programas)
  const SITIOS: Record<string, string> = { '/': 'Sistema', '/home': 'Carpetas de los usuarios', '/datos': 'Datos' };

  let d = $state<Detalle>();
  let fallo = $state('');
  let elegida = $state<{ usuario: string; nombre: string }>(); // de quién se ven las carpetas

  const estado = $derived(vivo.de(equipo.id) ?? 'apagado');
  const encendido = $derived(sePuedeApagar(estado));
  const fallido = $derived(vivo.equipos[equipo.id]?.fallido);
  const ajeno = (usuario: string) => !equipo.usuarios.some((u) => u.usuario === usuario);
  const sesiones = $derived([...(d?.sesiones ?? [])].sort((a, b) => Number(a.como === 'abierta') - Number(b.como === 'abierta')));
  /** Sin sesión: los asignados al equipo y, aparte, los demás que tienen carpeta en él. */
  const ausentes = $derived.by((): (Conectado & { nota: string; carpeta: boolean })[] => {
    if (!d) return [];
    const conPerfil = new Set(d.perfiles.map((p) => p.usuario));
    const suyos = equipo.usuarios.filter((u) => !d!.sesiones.some((s) => s.usuario === u.usuario));
    return [
      ...suyos.map((u) => ({ ...u, como: [], nota: conPerfil.has(u.usuario) ? 'sin sesión abierta' : 'no tiene carpeta en este equipo', carpeta: conPerfil.has(u.usuario) })),
      ...d.perfiles.filter((p) => ajeno(p.usuario)).map((p) => ({ ...p, como: [], nota: 'no es su equipo, pero tiene archivos en él', carpeta: true })),
    ];
  });
  const conSesion = $derived(!!d?.sesiones.some((s) => s.usuario === elegida?.usuario));
  const suya = $derived(d && [...d.sesiones, ...d.perfiles].find((p) => p.usuario === elegida?.usuario));
  const borrable = $derived(!propia && !!suya?.borrable);
  const memoria = $derived(d?.ram ? [
    { nombre: 'Programas', valor: d.ram.programas, color: 'var(--serie-1)' },
    ...(d.ram.arc ? [{ nombre: 'Caché de ZFS (ARC)', valor: d.ram.arc.usado, color: 'var(--serie-2)' }] : []),
    { nombre: 'Caché de Linux', valor: d.ram.cache, color: 'var(--serie-3)' },
    { nombre: 'Libre', valor: d.ram.libre, color: 'var(--linea)' },
  ] : []);

  $effect(() => {
    if (!encendido) {
      elegida = undefined;
      d = undefined; // lo de antes de apagarse ya no vale
      fallo = '';
      return;
    }
    let vuelta = 0, sigue = true, espera: ReturnType<typeof setTimeout>;
    async function pregunta() {
      if (!document.hidden) {
        try {
          const nuevo = await api.ficha(equipo.id, vuelta % (COMPLETA / CADA) === 0);
          if (!sigue) return;
          d = { ...d, ...nuevo };
          fallo = '';
          vuelta++;
        } catch (e) {
          if (!sigue) return;
          fallo = (e as Error).message;
          vuelta = 0;
        }
      }
      espera = setTimeout(pregunta, CADA);
    }
    pregunta();
    return () => {
      sigue = false;
      clearTimeout(espera);
    };
  });
  $effect(() => {
    eleccion.sistema = d?.sistema;
    return () => (eleccion.sistema = undefined);
  });
  function borrado(usuario: string) {
    if (d) d.perfiles = d.perfiles.filter((p) => p.usuario !== usuario);
    if (elegida?.usuario === usuario) elegida = undefined;
  }
  const pulsa = (p: { usuario: string; nombre: string }) => (elegida = elegida?.usuario === p.usuario ? undefined : { usuario: p.usuario, nombre: p.nombre });
</script>

<article aria-label="Datos de {equipo.id}">
  {#if !encendido}
    <p>
      {estado === 'reiniciando' ? 'Se está reiniciando. Los datos volverán cuando responda.'
      : estado === 'arrancando' ? 'Está arrancando. Los datos saldrán cuando responda.'
      : estado === 'apagando' ? 'Se está apagando.' : 'Está apagado: no hay datos que enseñar.'}
      {#if fallido && sePuedeEncender(estado)}El último intento de encenderlo falló: {cuando(fallido.cuando)}.{/if}
    </p>
  {:else if fallo}
    <p class="malo" role="alert">{fallo} {d ? 'Los datos pueden no estar al día.' : ''} Se vuelve a intentar.</p>
  {:else if !d}
    <p class="tenue">Preguntando al equipo…</p>
  {/if}

  {#if d}
    {#if propia && d.sistema}<p class="tenue sistema">{d.sistema.so}, encendido hace {hace(d.sistema.encendido)}</p>{/if}
    <div class={['ficha', { desglose: elegida }]}>
      <div class="apartados"><div class="columnas">
        <div>
          {#if d.ram}
            <section>
              <h2>Memoria</h2>
              <p><b>{tamano(d.ram.disponible)} disponibles</b> de {tamano(d.ram.total)}</p>
              <div class="reparto" role="img" aria-label={memoria.map((m) => `${m.nombre}: ${tamano(m.valor)}`).join(', ')}>
                {#each memoria as m (m.nombre)}<span title="{m.nombre}: {tamano(m.valor)}" style:--color={m.color} style:--parte={m.valor / d.ram.total}></span>{/each}
              </div>
              <ul class="leyenda">
                {#each memoria as m (m.nombre)}<li><i style:--color={m.color}></i>{m.nombre}<b>{tamano(m.valor)}</b></li>{/each}
              </ul>
              {#if d.ram.arc}
                <p class="tenue">El ARC es RAM que ZFS aprovecha para no leer del disco (puede llegar a {tamano(d.ram.arc.maximo)}). La devuelve cuando un
                  programa la necesita: por eso cuenta como disponible.</p>
              {/if}
              {#if d.ram.swap_usada > 2 ** 28}<p class="tenue">Además usa {tamano(d.ram.swap_usada)} de disco como memoria (swap), de {tamano(d.ram.swap)}.</p>{/if}
            </section>
          {/if}

          <section>
            <h2>Procesador</h2>
            {#if d.sistema?.cpu}<p>{d.sistema.cpu}</p>{/if}
            <Medidor nombre="Uso del procesador" parte={d.cpu.uso / 100} />
            <p class="tenue">{porcentaje(d.cpu.uso)} en uso, {d.cpu.hilos} hilos{d.cpu.temp ? `, ${d.cpu.temp} °C` : ''}</p>
          </section>

          {#if d.graficas.length}
            <section>
              <h2>{d.graficas.length > 1 ? 'Tarjetas gráficas' : 'Tarjeta gráfica'}</h2>
              {#each d.graficas as g, i (i)}
                <div class="cosa">
                  <p>{g.nombre}</p>
                  {#if g.vram}
                    <Medidor nombre="VRAM de {g.nombre}" parte={(g.vram_usada ?? 0) / g.vram} />
                    <p class="tenue">{tamano(g.vram_usada ?? 0)} de {tamano(g.vram)} de VRAM{g.uso === null ? '' : `, ${porcentaje(g.uso)} en uso`}{g.temp ? `, ${g.temp} °C` : ''}</p>
                  {/if}
                  <p class={g.controlador ? 'tenue' : 'malo'}>{g.controlador ? `Controlador ${g.controlador}` : 'Sin controlador'}</p>
                </div>
              {/each}
            </section>
          {/if}
        </div>
        <div>
          {#if d.programas?.length}
            <section>
              <h2>Lo que más memoria usa</h2>
              <table>
                <thead class="solo-lector"><tr><th>Programa</th><th>Usuario</th><th>Memoria</th><th>Procesador</th></tr></thead>
                <tbody>
                  {#each d.programas as p, i (i)}
                    <tr><td>{p.nombre}</td><td class="tenue">{p.usuario ?? 'sistema'}</td><td>{tamano(p.memoria)}</td><td class="tenue">{porcentaje(p.cpu)} CPU</td></tr>
                  {/each}
                </tbody>
              </table>
            </section>
          {/if}
        </div>
        <div>
          {#if d.discos?.length}
            <section>
              <h2>Discos</h2>
              {#each d.discos as x (x.punto)}
                {const pool = $derived(d.pools?.find((p) => p.nombre === x.pool))}
                <div class="cosa">
                  <p><b>{x.punto}</b> {SITIOS[x.punto] ?? ''} <span class="tenue">{x.tipo === 'zfs' ? `ZFS (${x.pool})` : x.tipo}</span></p>
                  <Medidor nombre="Ocupación de {x.punto}" parte={x.total ? x.usado / x.total : 0} />
                  <p class="tenue">{tamano(x.usado)} de {tamano(x.total)}, quedan {tamano(x.libre)}</p>
                  {#if pool}
                    <p class="tenue">
                      {#if pool.salud !== 'ONLINE'}<span class="malo">Estado: {pool.salud}.</span>{/if}
                      Compresión {veces(pool.compresion ?? 1)}{(pool.dedup ?? 1) > 1 ? ` y deduplicación ${veces(pool.dedup!)}` : ''}.
                      {#if pool.revisando}Se está revisando ahora.
                      {:else if pool.revision}Revisado hace {hace(pool.revision)}{pool.errores ? '' : ', sin errores'}.
                      {:else}Sin revisar todavía.{/if}
                      {#if pool.errores}<span class="malo">Con errores.</span>{/if}
                    </p>
                  {:else if d.pools?.length}
                    <p class="tenue">No es ZFS: no usa el ARC, sino la caché de Linux.</p>
                  {/if}
                </div>
              {/each}
              {#if d.pools?.length}
                <p class="tenue">{#if d.ram?.arc?.aciertos}El {porcentaje(d.ram.arc.aciertos)} de las lecturas de ZFS sale de la RAM (ARC), sin tocar el disco.{/if}
                  Con la compresión y la deduplicación caben más datos de los que dice el tamaño.</p>
              {/if}
            </section>
          {/if}
        </div>
      </div></div>
      <section class="personas">
        <h2>{propia ? 'Tú en este equipo' : 'Personas'}</h2>
        {#each sesiones as s, i (i)}
          {@render persona({ ...s, como: [s.como] }, `${COMO[s.como] ?? s.como}${s.ip ? ` desde ${s.ip}` : ''}${s.desde ? `, hace ${hace(s.desde)}` : ''}`, true)}
        {:else}
          {#if !propia}<p>No hay nadie con la sesión abierta.</p>{/if}
        {/each}
        {#each ausentes as p (p.usuario)}{@render persona(p, p.nota, p.carpeta)}{/each}
        {#if d.otros}<p class="tenue">{d.otros === 1 ? 'Otro usuario tiene' : `Otros ${d.otros} usuarios tienen`} la sesión abierta en este equipo.</p>{/if}
      </section>

      {#if elegida}
        {#key elegida.usuario}
          <Carpetas equipo={equipo.id} {...elegida} {borrable} enLista={suya?.en_lista} {conSesion} alBorrar={borrado} alCerrar={() => (elegida = undefined)} />
        {/key}
      {/if}
    </div>
    {#if d.avisos?.length}
      <ul class="avisos">
        {#each d.avisos as a (a.texto)}<li class={{ grave: a.grave }}>{a.texto}</li>{/each}
      </ul>
    {/if}
  {/if}
</article>

{#snippet persona(p: Conectado, nota: string, carpeta: boolean)}
  {#if carpeta}
    <button class="persona" aria-pressed={elegida?.usuario === p.usuario} title="Ver lo que ocupa cada carpeta" onclick={() => pulsa(p)}>
      <Persona persona={p} ajeno={ajeno(p.usuario)} />
      <span class="tenue">{nota}</span>
    </button>
  {:else}
    <div class="persona"><Persona persona={p} ajeno={ajeno(p.usuario)} /><span class="tenue">{nota}</span></div>
  {/if}
{/snippet}

<style>
  /* Más ancha que el resto de la página. */
  article { width: 95vw; min-height: 12rem; margin-inline: calc(50% - 47.5vw); padding: 1.25rem 1.5rem; border: 1px solid var(--linea); border-radius: 14px; background: var(--panel); animation: entra 0.25s var(--suave); }
  @keyframes entra { from { opacity: 0; translate: 0 10px; } }
  .ficha { display: grid; grid-template-columns: minmax(0, 1fr) 19rem; gap: 1.25rem 2rem; }
  .ficha.desglose { grid-template-columns: minmax(0, 1fr) 19rem minmax(20rem, 25rem); }
  .personas { padding-left: 1.5rem; border-left: 1px solid var(--linea); }
  h2 { margin-bottom: 0.5rem; font-size: 1rem; font-weight: 700; }
  .tenue { color: var(--tenue); font-size: 0.875rem; }
  .sistema { margin-bottom: 1rem; }
  .malo { color: var(--rojo); font-weight: 620; }
  .avisos { display: grid; gap: 0.35rem; margin-top: 1rem; padding: 0.75rem 1rem; border: 1px solid var(--linea); border-radius: var(--radio); background: var(--fondo); }
  .avisos .grave { color: var(--rojo); font-weight: 620; }
  /* Tres columnas; si no caben, la primera a la izquierda y las otras dos una sobre otra. */
  .apartados { container-type: inline-size; }
  .columnas { display: grid; align-items: start; gap: 0 2.5rem; }
  @container (min-width: 36rem) {
    .columnas { grid-template: auto 1fr / repeat(2, minmax(0, 1fr)); }
    .columnas > :first-child { grid-row: span 2; }
  }
  @container (min-width: 56rem) {
    .columnas { grid-template: auto / repeat(3, minmax(0, 1fr)); }
    .columnas > :first-child { grid-row: auto; }
  }
  section { margin-bottom: 1.75rem; font-variant-numeric: tabular-nums; }
  section > p + p { margin-top: 0.3rem; }
  .cosa + .cosa, .cosa + p { margin-top: 0.9rem; }
  .personas > p { margin-bottom: 0.5rem; }
  .persona { display: block; width: 100%; min-width: 0; margin-bottom: 0.25rem; padding: 0.35rem 0.6rem; border: 1px solid transparent; border-radius: 8px; background: none; line-height: 1.35; text-align: left; }
  button.persona { border-color: var(--linea); transition: background-color 0.2s, border-color 0.2s; }
  button.persona:hover { border-color: var(--tenue); }
  button.persona[aria-pressed='true'] { border-color: var(--tinta); background: var(--fondo); }
  .reparto { display: flex; gap: 2px; height: 14px; margin: 0.5rem 0 0.6rem; overflow: hidden; border-radius: 99px; }
  .reparto span { flex: 0 1 calc(var(--parte) * 100%); background: var(--color); transition: flex-basis 0.6s var(--suave); }
  .reparto span:last-child { flex-grow: 1; }
  .leyenda { display: grid; gap: 0.15rem; margin-bottom: 0.6rem; font-size: 0.9rem; }
  .leyenda li { display: flex; align-items: center; gap: 0.5rem; }
  .leyenda i { width: 0.75rem; height: 0.75rem; border-radius: 3px; background: var(--color); }
  .leyenda b { margin-left: auto; font-weight: 620; }
  table { width: 100%; border-collapse: collapse; font-size: 0.9rem; }
  td { padding: 0.2rem 0.5rem 0.2rem 0; overflow-wrap: anywhere; }
  td:nth-child(n + 3) { text-align: right; white-space: nowrap; }
  td:last-child { padding-right: 0; }
  @media (max-width: 75rem) {
    .ficha.desglose { grid-template-columns: minmax(0, 1fr) minmax(20rem, 25rem); }
    .desglose .apartados { grid-row: span 2; }
    .desglose .personas { padding-left: 0; border: 0; }
  }
  /* Una sola columna: las personas primero, con sus carpetas justo debajo. */
  @media (max-width: 52rem) {
    article { padding: 1rem; }
    .ficha, .ficha.desglose { grid-template-columns: minmax(0, 1fr); }
    .apartados { order: 1; }
    .personas { margin: 0; padding: 0; border: 0; }
  }
</style>
