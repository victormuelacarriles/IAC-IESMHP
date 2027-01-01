const decimal = (n: number, d: number) => n.toLocaleString('es-ES', { maximumFractionDigits: d });

/** Bytes en la unidad que mejor se lea: «21 GB», «1,6 TB», «512 MB». */
export function tamano(bytes: number): string {
  if (bytes > 0 && bytes < 2 ** 19) return 'menos de 1 MB';
  let [n, i] = [bytes / 2 ** 20, 0];
  while (n >= 1000 && i < 2) [n, i] = [n / 1024, i + 1];
  return `${decimal(n, n < 10 && i ? 1 : 0)} ${['MB', 'GB', 'TB'][i]}`;
}
export const veces = (n: number) => `×${decimal(n, 2)}`;
export const porcentaje = (n: number) => `${Math.round(n)} %`;

/** Tiempo desde un instante (segundos de época): «3 horas». */
export function hace(epoca: number): string {
  const s = Math.max(0, Date.now() / 1000 - epoca);
  for (const [divisor, uno, varios] of [[86400, 'día', 'días'], [3600, 'hora', 'horas'], [60, 'minuto', 'minutos']] as const) {
    const n = Math.floor(s / divisor);
    if (n) return `${n} ${n === 1 ? uno : varios}`;
  }
  return 'menos de un minuto';
}

/** Cuándo se usó un perfil, por su archivo más reciente (segundos de época). */
export function uso(epoca: number): { fecha: string; sin: string } {
  const d = new Date(epoca * 1000), dias = Math.max(0, Math.round((new Date().setHours(0, 0, 0, 0) - new Date(d).setHours(0, 0, 0, 0)) / 86_400_000));
  return {
    fecha: d.toLocaleDateString('es-ES', { day: 'numeric', month: 'long', year: 'numeric' }),
    sin: dias === 0 ? 'usado hoy' : dias === 1 ? '1 día sin usarse' : `${dias} días sin usarse`,
  };
}

/** Un momento pasado (ms de época): «hoy, 15:02», «ayer, 9:30», «28 dic, 9:30». */
export function cuando(ms: number): string {
  const d = new Date(ms), hora = d.toLocaleTimeString('es-ES', { hour: 'numeric', minute: '2-digit' });
  const ayer = new Date();
  ayer.setDate(ayer.getDate() - 1);
  const dia = d.toDateString() === new Date().toDateString() ? 'hoy'
    : d.toDateString() === ayer.toDateString() ? 'ayer' : d.toLocaleDateString('es-ES', { day: 'numeric', month: 'short' });
  return `${dia}, ${hora}`;
}
