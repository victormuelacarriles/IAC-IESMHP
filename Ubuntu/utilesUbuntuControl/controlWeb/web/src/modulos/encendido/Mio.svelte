<script lang="ts">
  import type { Ficha } from '../../lib/api';
  import { copia, enciende } from '../../lib/avisos.svelte';
  import { cuando } from '../../lib/texto';
  import { minutos, sePuedeEncender, TEXTO, vivo } from '../../lib/vivo.svelte';

  let { equipo }: { equipo: Ficha } = $props();
  let pidiendo = $state(false);
  const estado = $derived(vivo.de(equipo.id) ?? 'apagado');
  const encendido = $derived(estado === 'encendido' || estado === 'listo');
  const texto = $derived(
    estado === 'apagado' ? 'Encender'
    : estado === 'fallo' ? 'No arranca: reintentar'
    : estado === 'arrancando' ? `Arrancando ${minutos(vivo.segundos(equipo.id))}`
    : encendido ? equipo.ip : TEXTO[estado],
  );
  const fallido = $derived(vivo.equipos[equipo.id]?.fallido);
  const ayuda = $derived(
    sePuedeEncender(estado) ? `Tu equipo. ${fallido ? `Último intento: ${cuando(fallido.cuando)}. ` : ''}Pulsa para encenderlo`
    : encendido ? `Tu equipo. ${TEXTO[estado]}. Pulsa para copiar su dirección` : 'Tu equipo',
  );

  async function pulsa() {
    if (encendido) return copia(equipo.ip);
    pidiendo = true;
    await enciende([equipo.id]);
    pidiendo = false;
  }
</script>

<button class={estado} title={ayuda} disabled={pidiendo || !(encendido || sePuedeEncender(estado))} onclick={pulsa}>
  <b>{equipo.id}</b>
  <span>{texto}</span>
</button>

<style>
  button {
    display: grid;
    justify-items: start;
    align-content: center;
    min-width: 6.75rem;
    min-height: 44px;
    padding: 0.2rem 0.75rem;
    border: 0;
    border-radius: 8px;
    background: var(--pantalla);
    color: #fff;
    line-height: 1.25;
    text-align: left;
    transition: background-color 0.6s, filter 0.15s;
  }
  button:hover:not(:disabled) { filter: brightness(1.15); }
  button:disabled { cursor: default; }
  b { font-size: 0.95rem; font-stretch: 112%; }
  span { font-size: 0.8rem; font-variant-numeric: tabular-nums; }
  .apagado span { text-decoration: underline; text-underline-offset: 2px; }
  .arrancando { background: var(--arrancando); }
  .encendido, .apagando, .reiniciando { background: var(--encendido); }
  .listo { background: var(--listo); }
  .fallo { color: var(--fallo); box-shadow: inset 0 0 0 2px var(--fallo); }
</style>
