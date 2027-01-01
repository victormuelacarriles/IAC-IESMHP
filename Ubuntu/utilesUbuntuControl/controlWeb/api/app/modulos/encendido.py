"""Módulo «encendido»: ver el estado de los equipos en vivo y encenderlos."""
import json

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from ..comun import equipos_de, identificado, ip_de, maquinas, persona_de, registro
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
    hechos, fallidos = [], []
    for e in pedidos:
        try:
            if maquinas.enciende(e):
                hechos.append(e)
        except (OSError, ValueError) as x:
            registro.error("ENCENDER %s: no se ha podido enviar la señal: %s", e, x)
            fallidos.append(e)
    registro.info("ENCENDER usuario=%s ip=%s reales=%s simulados=%s", persona.usuario, ip_de(peticion),
                  ",".join(e for e in hechos if maquinas.es_real(e)) or "-",
                  ",".join(e for e in hechos if not maquinas.es_real(e)) or "-")
    if fallidos:
        raise HTTPException(502, f"No se ha podido enviar la señal de encendido a {', '.join(fallidos)}.")
    return {"encendiendo": hechos}


@rutas.get("/eventos")
async def eventos(peticion: Request, persona: Persona = Depends(identificado)):
    galleta = peticion.cookies.get(GALLETA)
    tablero = maquinas.tablero

    async def emite():
        suscripcion = tablero.suscribe()
        try:
            yield f"data: {json.dumps(tablero.foto(equipos_de(persona)))}\n\n"
            while True:
                cambiados = await suscripcion.espera(LATIDO)
                actual = persona_de(galleta)
                if not actual:
                    return
                cambiados &= set(equipos_de(actual))
                yield f"data: {json.dumps(tablero.foto(sorted(cambiados)))}\n\n" if cambiados else ": latido\n\n"
        finally:
            tablero.olvida(suscripcion)

    return StreamingResponse(emite(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
