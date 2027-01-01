"""Entrada de la aplicación: sesión del usuario y módulos."""
import asyncio
from contextlib import asynccontextmanager
from urllib.parse import urlsplit

from fastapi import Depends, FastAPI, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from .comun import (SOLO, aulas_de, directorio, gente, identificado, intentos, ip_de, maquinas, registro, sesiones,
                    vigila_datos)
from .modulos import encendido
from .sesiones import GALLETA
from .tipos import Persona, Rechazo


@asynccontextmanager
async def _vida(_app):
    await maquinas.ronda()             # para no enseñar como apagado lo que ya está encendido
    tareas = [asyncio.create_task(vigila_datos()), asyncio.create_task(maquinas.vigila()),
              asyncio.create_task(gente.vigila())]
    yield
    for t in tareas:
        t.cancel()


app = FastAPI(lifespan=_vida, docs_url=None, redoc_url=None, openapi_url=None)
app.include_router(encendido.rutas)


class Credenciales(BaseModel):
    usuario: str = Field(max_length=64)
    clave: str = Field(max_length=256)


@app.middleware("http")
async def mismo_origen(peticion: Request, sigue):
    """Rechaza las órdenes que lance otra página web desde el navegador del usuario."""
    origen = peticion.headers.get("origin")
    if peticion.method != "GET" and origen and urlsplit(origen).netloc != peticion.headers.get("host"):
        return JSONResponse({"detail": "Origen no permitido."}, 403)
    respuesta = await sigue(peticion)
    respuesta.headers.setdefault("Cache-Control", "no-store")
    return respuesta


def perfil(persona: Persona) -> dict:
    def ficha(eq: str) -> dict:
        e = directorio.equipos[eq]
        t = maquinas.tiempos(eq)
        return {"id": e.id, "ip": e.ip, "real": maquinas.es_real(eq),
                "tiempos": {"arranque": t.arranque, "limite": t.limite}}

    return {
        "usuario": persona.usuario,
        "nombre": persona.corto,
        "profesor": persona.tipo == "P",
        "equipos": [ficha(e) for e in persona.equipos if e in directorio.equipos],
        "aulas": [{
            "id": aula,
            "equipos": [ficha(e.id) | {"usuarios": [{"usuario": p.usuario, "nombre": p.corto} for p in e.usuarios]}
                        for e in directorio.equipos.values() if e.aula == aula],
        } for aula in aulas_de(persona)],
    }


@app.get("/api/modo")
async def modo():
    return {"usuarios": directorio.usuarios, "simulados": maquinas.hay_simulados, "reales": maquinas.reales[:5],
            "cuentas": directorio.cuentas}


@app.get("/api/sesion")
async def sesion(persona: Persona = Depends(identificado)):
    return perfil(persona)


@app.post("/api/sesion")
def entra(datos: Credenciales, peticion: Request, respuesta: Response):
    # «def» y no «async def»: comprobar la contraseña en el AD puede tardar y no debe parar al resto.
    usuario = datos.usuario.strip().lower().split("@")[0].split("\\")[-1]
    ip = ip_de(peticion)
    if not usuario or not datos.clave:
        raise HTTPException(400, "Escribe tu usuario y tu contraseña.")
    if SOLO and usuario not in SOLO:
        raise HTTPException(403, "Esta web está en pruebas y todavía no admite tu usuario.")
    if falta := intentos.apunta(usuario, ip):
        minutos = -(-falta // 60)
        raise HTTPException(429, f"Demasiados intentos. Prueba otra vez dentro de {minutos} min.")
    try:
        persona = directorio.autentica(usuario, datos.clave)
    except Rechazo as x:
        if not x.cuenta:
            intentos.borra(usuario, ip, todos=False)
        # Un usuario desconocido no se escribe: a veces es la contraseña puesta en la casilla que no es.
        registro.warning("ENTRADA rechazada usuario=%s ip=%s motivo=%s",
                         usuario if usuario in directorio.personas else "(desconocido)", ip, x.motivo)
        raise HTTPException(x.codigo, x.mensaje) from None
    intentos.borra(usuario, ip, todos=True)
    registro.info("ENTRADA usuario=%s ip=%s", usuario, ip)
    respuesta.set_cookie(GALLETA, sesiones.abre(usuario), httponly=True, secure=True, samesite="strict", path="/")
    return perfil(persona)


@app.delete("/api/sesion", status_code=204)
async def sale(peticion: Request, respuesta: Response):
    sesiones.cierra(peticion.cookies.get(GALLETA))
    respuesta.delete_cookie(GALLETA, path="/", secure=True, httponly=True, samesite="strict")


@app.post("/api/simulacion/reinicia", status_code=204)
async def reinicia(persona: Persona = Depends(identificado)):
    """Solo toca los equipos simulados."""
    if directorio.usuarios == "reales" and persona.tipo != "P":
        raise HTTPException(403, "Solo un profesor puede volver a empezar la simulación.")
    maquinas.reinicia_simulados()
