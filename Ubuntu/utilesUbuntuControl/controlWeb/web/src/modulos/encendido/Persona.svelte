<script lang="ts">
  import type { Conectado } from '../../lib/api';
  import { COMO } from '../../lib/vivo.svelte';

  /** «ajeno»: no está asignado a este equipo. */
  let { persona: p, ajeno }: { persona: Conectado; ajeno: boolean } = $props();
  const como = $derived(p.como.map((c) => COMO[c] ?? c).join(' y '));
</script>

<span class={['persona', { conectado: p.como.some((c) => c !== 'abierta'), ajeno }]}
  title="{p.nombre || p.usuario} ({p.usuario}){ajeno ? ', no asignado a este equipo' : ''}{como ? `: ${como}` : ''}">
  <span class="nombre">{p.nombre || p.usuario}</span>{#if p.nombre}<span>({p.usuario})</span>{/if}
  <span class="solo-lector">{ajeno ? 'no asignado a este equipo' : ''} {como}</span>
</span>

<style>
  .persona { display: flex; gap: 0.15em; color: var(--tenue); font-style: italic; white-space: nowrap; }
  .nombre { padding-right: 0.15em; overflow: hidden; /* sin el margen, la cursiva se recorta */ text-overflow: ellipsis; }
  .conectado { color: var(--tinta); font-style: normal; font-weight: 700; text-decoration: underline; text-underline-offset: 2px; }
  .ajeno { color: var(--rojo); }
</style>
