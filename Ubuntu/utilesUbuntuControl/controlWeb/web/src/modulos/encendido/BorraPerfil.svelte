<script lang="ts">
  import { borraPerfil } from '../../lib/avisos.svelte';
  import { tamano, uso } from '../../lib/texto';

  /** Confirmación: hay que escribir el usuario. «tam» y «reciente»: de su carpeta, si ya se saben. */
  let { equipo, usuario, nombre, enLista, tam, reciente, alBorrar, alCerrar }: {
    equipo: string;
    usuario: string;
    nombre: string;
    enLista: boolean;
    tam?: number;
    reciente: number | null;
    alBorrar: (usuario: string) => void;
    alCerrar: () => void;
  } = $props();

  let escrito = $state('');
  let pidiendo = $state(false);
  const coincide = $derived(escrito.trim().toLowerCase() === usuario);

  async function envia(e: SubmitEvent) {
    e.preventDefault();
    if (!coincide || pidiendo) return;
    pidiendo = true;
    const quien = usuario;
    if (await borraPerfil(equipo, quien, escrito)) alBorrar(quien);
    alCerrar();
  }
  function abre(d: HTMLDialogElement) {
    d.showModal();
  }
</script>

<dialog {@attach abre} onclose={alCerrar} aria-labelledby="titulo-borrar">
  <h2 id="titulo-borrar">¿Borrar el perfil de {nombre || usuario} en {equipo}?</h2>
  {#if !enLista}
    <p class="aviso"><b>No está en la lista de usuarios.</b> Puede ser un profesor, un antiguo alumno o una cuenta del equipo. Asegúrate antes de seguir.</p>
  {/if}
  {#if reciente}<p>Su archivo más reciente es del {uso(reciente).fecha}: {uso(reciente).sin}.</p>{/if}
  <p>Se borra toda su carpeta{tam ? ` (${tamano(tam)})` : ''}: documentos, descargas, máquinas virtuales y ajustes. <b>No se puede deshacer.</b></p>
  <p>Solo afecta a {equipo}. Su cuenta del centro sigue igual y, si vuelve a entrar, empezará con una carpeta vacía. Lo que tenga fuera de ella, como en /datos, no se toca.</p>
  <form onsubmit={envia}>
    <label for="confirma">Para confirmarlo, escribe su usuario: <b>{usuario}</b></label>
    <!-- svelte-ignore a11y_autofocus -->
    <input id="confirma" bind:value={escrito} autofocus autocomplete="off" autocapitalize="none" spellcheck="false" disabled={pidiendo} />
    <div class="botones">
      <button class="boton peligro" disabled={!coincide || pidiendo}>{pidiendo ? 'Borrando. Puede tardar un minuto…' : 'Borrar perfil'}</button>
      <button type="button" class="boton suave" disabled={pidiendo} onclick={alCerrar}>Cancelar</button>
    </div>
  </form>
</dialog>

<style>
  .aviso { padding: 0.75rem 1rem; border: 1px solid var(--rojo); border-radius: var(--radio); }
  .aviso b { color: var(--rojo); }
  form { margin-top: 1.25rem; }
  input { width: 100%; min-height: 48px; margin-top: 0.4rem; padding: 0 0.85rem; border: 1px solid var(--tenue); border-radius: 8px; background: var(--panel); }
</style>
