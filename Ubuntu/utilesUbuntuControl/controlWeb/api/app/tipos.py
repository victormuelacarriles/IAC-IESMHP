"""Datos comunes a la simulación y, más adelante, a los equipos reales."""
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Persona:
    usuario: str
    nombre: str
    tipo: str                      # "A" alumno, "P" profesor
    equipos: tuple[str, ...]


@dataclass(frozen=True)
class Equipo:
    id: str                        # SMRD-07
    ip: str
    usuarios: tuple[Persona, ...] = field(default=())

    @property
    def aula(self) -> str:
        return self.id.rsplit("-", 1)[0]


@dataclass(frozen=True)
class Tiempos:
    arranque: int                  # s que suele tardar (solo para dibujar el avance)
    limite: int                    # s sin respuesta hasta darlo por fallido
