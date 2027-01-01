"""Módulo «encendido»: ver el estado de los equipos en vivo y encenderlos."""
import json

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from ..comun import centro, equipos_de, identificado, ip_de, registro, sesiones
from ..sesiones import GALLETA
from ..tipos import Persona

rutas = APIRouter(prefix="/api/encendido")
LATIDO = 15                        # s: mantiene viva la conexión y comprueba la sesión


class Peticion(BaseModel):
    equipos: list[str] = Field(min_length=1, max_length=100)


@rutas.post("")
async def enciende(datos: Peticion, peticion: Request, persona: Persona = Depends(identificado)):
    pedidos = list(dict.fromkeys(datos.equipos))
    if not set(pedidos) <= set(equipos_de(persona)):
        registro.warning("ENCENDER denegado usuario=%s ip=%s", persona.usuario, ip_de(peticion))
        raise HTTPException(403, "No puedes encender alguno de esos equipos.")
    hechos = [e for e in pedidos if centro.enciende(e)]
    registro.info("ENCENDER usuario=%s ip=%s modo=%s equipos=%s",
                  persona.usuario, ip_de(peticion), centro.nombre, ",".join(hechos) or "-")
    return {"encendiendo": hechos}


@rutas.get("/eventos")
async def eventos(peticion: Request, persona: Persona = Depends(identificado)):
    galleta = peticion.cookies.get(GALLETA)
    visibles = set(equipos_de(persona))
    tablero = centro.tablero

    async def emite():
        suscripcion = tablero.suscribe()
        try:
            yield f"data: {json.dumps(tablero.foto(sorted(visibles)))}\n\n"
            while True:
                cambiados = await suscripcion.espera(LATIDO) & visibles
                if not sesiones.busca(galleta):
                    return
                yield f"data: {json.dumps(tablero.foto(sorted(cambiados)))}\n\n" if cambiados else ": latido\n\n"
        finally:
            tablero.olvida(suscripcion)

    return StreamingResponse(emite(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
