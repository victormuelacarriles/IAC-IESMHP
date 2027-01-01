<script lang="ts">
  /** Barra de ocupación. Cambia de color cuando queda poco. */
  let { nombre, parte }: { nombre: string; parte: number } = $props();
  const p = $derived(Math.min(1, Math.max(0, parte)));
</script>

<div class={['medidor', p > 0.9 ? 'lleno' : p > 0.75 && 'justo']} role="meter" aria-label={nombre} aria-valuemin="0" aria-valuemax="100"
  aria-valuenow={Math.round(p * 100)} style:--parte={p}><span></span></div>

<style>
  .medidor { --color: var(--serie-1); height: 8px; margin: 0.35rem 0 0.3rem; overflow: hidden; border-radius: 99px; background: color-mix(in srgb, var(--color) 20%, var(--panel)); }
  .justo { --color: var(--serie-3); }
  .lleno { --color: var(--rojo); }
  span { display: block; height: 100%; border-radius: 99px; background: var(--color); transform: translateX(calc((var(--parte) - 1) * 100%)); transition: transform 0.6s var(--suave), background-color 0.4s; }
</style>
