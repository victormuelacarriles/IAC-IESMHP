import type { Component } from 'svelte';
import type { Perfil } from './lib/api';
import Cabecera from './modulos/encendido/Cabecera.svelte';
import Encendido from './modulos/encendido/Encendido.svelte';

/** Cada utilidad de la web es una entrada de esta lista; el menú sale cuando hay más de una. */
interface Modulo {
  id: string;
  titulo: string;
  soloProfesores?: boolean;
  vista: Component<{ perfil: Perfil }>;
  /** Lo que pone el módulo en la franja superior; solo a los profesores. */
  cabecera?: Component<{ perfil: Perfil }>;
}

const MODULOS: Modulo[] = [{ id: 'encendido', titulo: 'Equipos', vista: Encendido, cabecera: Cabecera }];

export const modulosDe = (p: Perfil) => MODULOS.filter((m) => p.profesor || !m.soloProfesores);
