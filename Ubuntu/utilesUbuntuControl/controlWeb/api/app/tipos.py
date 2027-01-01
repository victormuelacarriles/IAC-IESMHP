"""Datos comunes a la simulación y, más adelante, a los equipos reales."""
from dataclasses import dataclass, field

PARTICULAS = {"de", "del", "la", "las", "los", "y"}


@dataclass(frozen=True)
class Persona:
    usuario: str
    nombre: str                    # completo: no sale del servidor
    tipo: str                      # "A" alumno, "P" profesor
    equipos: tuple[str, ...]

    @property
    def corto(self) -> str:
        """Lo único que se enseña: el nombre y las iniciales de los apellidos. «Ana Ozores Ruiz» -> «Ana OR»."""
        nombre, *apellidos = self.nombre.split() or [""]
        return f"{nombre} {''.join(a[0].upper() for a in apellidos if a.lower() not in PARTICULAS)}".strip()


@dataclass(frozen=True)
class Equipo:
    id: str                        # SMRD-07
    ip: str
    mac: str = ""
    usuarios: tuple[Persona, ...] = field(default=())

    @property
    def aula(self) -> str:
        return self.id.rsplit("-", 1)[0]


class Rechazo(Exception):
    """No se deja entrar. «mensaje» es para la persona; «motivo», para el registro."""

    def __init__(self, codigo: int, mensaje: str, motivo: str, cuenta: bool = False):
        super().__init__(motivo)
        self.codigo, self.mensaje, self.motivo = codigo, mensaje, motivo
        self.cuenta = cuenta       # cuenta como intento fallido


@dataclass(frozen=True)
class Tiempos:
    arranque: int                  # s que suele tardar (solo para dibujar el avance)
    limite: int                    # s sin respuesta hasta darlo por fallido
