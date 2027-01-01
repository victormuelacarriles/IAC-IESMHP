<script lang="ts">
  import { api, type Modo, type Perfil } from './lib/api';

  let { cuentas, nota, alEntrar }: { cuentas: Modo['cuentas']; nota: string; alEntrar: (p: Perfil) => void } = $props();
  let usuario = $state('');
  let clave = $state('');
  let error = $state('');
  let entrando = $state(false);

  async function entra(e?: SubmitEvent) {
    e?.preventDefault();
    if (entrando) return;
    entrando = true;
    error = '';
    try {
      alEntrar(await api.entra(usuario, clave));
    } catch (x) {
      error = (x as Error).message;
      clave = '';
    } finally {
      entrando = false;
    }
  }
  function prueba(c: Modo['cuentas'][number]) {
    usuario = c.usuario;
    clave = c.clave;
    entra();
  }
</script>

<main>
  <img src="/logo.png" alt="IES Miguel Herrero" width="455" height="111" />
  <form onsubmit={entra}>
    <div>
      <h1>Enciende tu equipo del aula</h1>
      <p class="tenue">Entra con tu usuario del centro.</p>
    </div>
    {#if nota}<p class="nota">{nota}</p>{/if}
    <label>Usuario
      <input bind:value={usuario} name="username" autocomplete="username" autocapitalize="none" spellcheck="false" required />
    </label>
    <label>Contraseña
      <input bind:value={clave} name="password" type="password" autocomplete="current-password" required />
    </label>
    <p class="error" role="alert">{error}</p>
    <button class="boton" disabled={entrando}>{entrando ? 'Entrando…' : 'Entrar'}</button>
  </form>
  {#if cuentas.length}
    <section>
      <h2>Entrar con una cuenta de prueba</h2>
      <div class="cuentas">
        {#each cuentas as c (c.usuario)}
          <button class="boton suave chico" onclick={() => prueba(c)} disabled={entrando}>{c.texto}</button>
        {/each}
      </div>
    </section>
  {/if}
</main>

<style>
  main { display: grid; gap: 1.75rem; width: min(100% - 2rem, 25rem); margin: 0 auto; padding: clamp(2rem, 11vh, 7rem) 0 2rem; }
  img { width: 100%; max-width: 20rem; height: auto; }
  form { display: grid; gap: 1rem; }
  h1 { font-size: 1.75rem; }
  .tenue { margin-top: 0.35rem; color: var(--tenue); }
  label { display: grid; gap: 0.3rem; font-weight: 600; }
  input { width: 100%; min-height: 48px; padding: 0 0.85rem; border: 1px solid var(--tenue); border-radius: 8px; background: var(--panel); font-weight: 400; }
  .nota { padding: 0.6rem 0.85rem; border-left: 4px solid var(--arrancando); background: var(--panel); }
  .error { color: var(--rojo); font-weight: 600; }
  .error:empty { display: none; }
  form .boton { min-height: 48px; }
  section { display: grid; gap: 0.6rem; padding-top: 1.25rem; border-top: 1px solid var(--linea); }
  h2 { font-size: 0.95rem; font-stretch: 100%; }
  .cuentas { display: flex; flex-wrap: wrap; gap: 0.5rem; }
</style>
