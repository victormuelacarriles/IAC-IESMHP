<script lang="ts">
  import { onMount } from 'svelte';
  import { flip } from 'svelte/animate';
  import { fly } from 'svelte/transition';
  import { api, ErrorApi, type Modo, type Perfil } from './lib/api';
  import { avisos } from './lib/avisos.svelte';
  import { rapidez } from './lib/movimiento';
  import { vivo } from './lib/vivo.svelte';
  import Entrada from './Entrada.svelte';
  import { modulosDe } from './modulos';

  let modo = $state<Modo>();
  let perfil = $state<Perfil>();
  let cargando = $state(true);
  let fallo = $state('');
  let nota = $state('');
  let elegido = $state(0);

  const modulos = $derived(perfil ? modulosDe(perfil) : []);
  const Modulo = $derived(modulos[elegido]?.vista);
  const Cabecera = $derived(perfil?.profesor ? modulos[elegido]?.cabecera : undefined);

  function dentro(p: Perfil) {
    nota = '';
    elegido = 0;
    perfil = p;
    vivo.conecta(() => fuera('La sesión ha caducado. Vuelve a entrar.'));
  }
  function fuera(porque = '') {
    vivo.desconecta();
    perfil = undefined;
    nota = porque;
  }
  async function sale() {
    try {
      await api.sale();
      fuera();
    } catch (e) {
      avisos.pon(`No se ha podido salir. ${(e as Error).message}`, true);
    }
  }
  async function reinicia() {
    await api.reinicia().catch((e: Error) => avisos.pon(e.message, true));
  }
  async function carga() {
    cargando = true;
    fallo = '';
    try {
      modo = await api.modo();
      dentro(await api.sesion());
    } catch (e) {
      if (!(e instanceof ErrorApi && e.codigo === 401)) fallo = (e as Error).message;
    }
    cargando = false;
  }
  onMount(() => {
    carga();
    return () => vivo.desconecta();
  });
</script>

{#if modo?.simulados}
  <div class="simulacion">
    {#if modo.usuarios === 'simulados'}
      <p><strong>Simulación.</strong> Las personas y los equipos son inventados: aquí no se enciende nada de verdad.</p>
    {:else if modo.reales.length}
      <p><strong>En pruebas.</strong> Solo se enciende de verdad {modo.reales.join(', ')}. Los demás equipos son simulados.</p>
    {:else}
      <p><strong>En pruebas.</strong> Entras con tu usuario real, pero los equipos son simulados: no se enciende nada de verdad.</p>
    {/if}
    {#if perfil && (perfil.profesor || modo.usuarios === 'simulados')}<button onclick={reinicia}>Volver a empezar</button>{/if}
  </div>
{/if}

{#if perfil}
  <header>
    <img src="/logo.png" alt="IES Miguel Herrero" width="455" height="111" />
    {#if modulos.length > 1}
      <nav aria-label="Utilidades">
        {#each modulos as m, i (m.id)}
          <button aria-current={i === elegido ? 'page' : undefined} onclick={() => (elegido = i)}>{m.titulo}</button>
        {/each}
      </nav>
    {/if}
    {#if Cabecera}<Cabecera {perfil} />{/if}
    <div class={['persona', { junto: Cabecera }]}>
      <span>{perfil.nombre}</span>
      <button class="boton suave chico" onclick={sale}>Salir</button>
    </div>
  </header>
  {#if !vivo.conectado}
    <p class="corte" role="status">Sin conexión con el servidor. Los estados pueden no estar al día; se reintenta solo.</p>
  {/if}
  <main><Modulo {perfil} /></main>
{:else if fallo}
  <main class="aviso">
    <h1>No se puede abrir la página</h1>
    <p>{fallo}</p>
    <button class="boton" onclick={carga}>Reintentar</button>
  </main>
{:else if !cargando}
  <Entrada cuentas={modo?.cuentas ?? []} {nota} alEntrar={dentro} />
{/if}

<div class="avisos" role="status">
  {#each avisos.lista as a (a.n)}
    <p class={{ malo: a.malo }} animate:flip={{ duration: rapidez(200) }} transition:fly={{ y: 24, duration: rapidez(250) }}>{a.texto}</p>
  {/each}
</div>

<style>
  .simulacion {
    display: flex;
    flex-wrap: wrap;
    gap: 0.25rem 1rem;
    align-items: center;
    justify-content: center;
    padding: 0.4rem 1rem;
    background: #ffd76a;
    color: #2b2100;
    font-size: 0.875rem;
  }
  .simulacion button {
    min-height: 28px;
    padding: 0 0.25rem;
    border: 0;
    background: none;
    font-weight: 650;
    text-decoration: underline;
    text-underline-offset: 3px;
  }
  header {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.6rem 1.25rem;
    padding: 0.6rem clamp(1rem, 3vw, 2.5rem);
    background: var(--panel);
    border-bottom: 1px solid var(--linea);
  }
  header img { width: auto; height: 40px; }
  nav { display: flex; gap: 0.25rem; }
  nav button { min-height: 40px; padding: 0 0.75rem; border: 0; border-radius: 8px; background: none; font-weight: 600; }
  nav button[aria-current] { background: var(--fondo); }
  .persona { display: flex; align-items: center; gap: 0.75rem; margin-left: auto; min-width: 0; }
  /* Con los equipos del profesor al lado, van juntos a la derecha. */
  .persona.junto { margin-left: 0; padding-left: 1.25rem; border-left: 1px solid var(--linea); }
  .persona span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  main { max-width: 1280px; margin: 0 auto; padding: 1rem clamp(1rem, 3vw, 2.5rem) 7rem; }
  .aviso { display: grid; justify-items: start; gap: 1rem; max-width: 34rem; padding-top: 15vh; }
  .corte { padding: 0.6rem 1rem; background: var(--rojo); color: var(--panel); text-align: center; animation: asoma 0.3s 1.5s backwards; }
  @keyframes asoma { from { opacity: 0; } }
  .avisos { position: fixed; right: 1rem; bottom: 1rem; left: 1rem; z-index: 20; display: grid; justify-items: end; gap: 0.5rem; pointer-events: none; }
  .avisos p { max-width: 26rem; padding: 0.7rem 1rem; border-radius: 8px; background: var(--tinta); color: var(--fondo); box-shadow: 0 6px 24px rgb(0 0 0 / 0.25); }
  .avisos p.malo { background: #a81814; color: #fff; }
  @media (max-width: 72rem) {
    header { column-gap: 0.9rem; }
    header img { height: 32px; }
    .persona.junto { padding-left: 0.9rem; }
    .persona span { max-width: 7rem; font-size: 0.85rem; line-height: 1.2; text-align: right; white-space: normal; }
  }
  @media (max-width: 48rem) {
    .persona { flex: 1; justify-content: flex-end; }
    .persona.junto { padding-left: 0; border: 0; }
    .persona span { max-width: none; }
  }
</style>
