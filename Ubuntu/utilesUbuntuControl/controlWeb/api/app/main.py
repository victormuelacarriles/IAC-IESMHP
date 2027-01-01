"""Entrada de la aplicación: sesión del usuario y módulos."""
from urllib.parse import urlsplit

from fastapi import Depends, FastAPI, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from .comun import aulas_de, centro, identificado, intentos, ip_de, registro, sesiones
from .modulos import encendido
from .sesiones import GALLETA
from .tipos import Persona

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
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
        e = centro.equipos[eq]
        return {"id": e.id, "ip": e.ip}

    return {
        "usuario": persona.usuario,
        "nombre": persona.nombre,
        "profesor": persona.tipo == "P",
        "equipos": [ficha(e) for e in persona.equipos],
        "aulas": [{
            "id": aula,
            "equipos": [ficha(e.id) | {"usuarios": [{"usuario": p.usuario, "nombre": p.nombre} for p in e.usuarios]}
                        for e in centro.equipos.values() if e.aula == aula],
        } for aula in aulas_de(persona)],
        "tiempos": {"arranque": centro.tiempos.arranque, "limite": centro.tiempos.limite},
    }


@app.get("/api/modo")
async def modo():
    return {"modo": centro.nombre, "cuentas": centro.cuentas}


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
    if falta := intentos.espera(usuario, ip):
        minutos = -(-falta // 60)
        raise HTTPException(429, f"Demasiados intentos. Prueba otra vez dentro de {minutos} min.")
    persona = centro.autentica(usuario, datos.clave)
    if not persona:
        intentos.falla(usuario, ip)
        # Un usuario desconocido no se escribe: a veces es la contraseña puesta en la casilla que no es.
        registro.warning("ENTRADA fallida usuario=%s ip=%s",
                         usuario if usuario in centro.personas else "(desconocido)", ip)
        raise HTTPException(401, "El usuario o la contraseña no son correctos.")
    intentos.acierta(usuario)
    registro.info("ENTRADA usuario=%s ip=%s", usuario, ip)
    respuesta.set_cookie(GALLETA, sesiones.abre(persona), httponly=True, secure=True, samesite="strict", path="/")
    return perfil(persona)


@app.delete("/api/sesion", status_code=204)
async def sale(peticion: Request, respuesta: Response):
    sesiones.cierra(peticion.cookies.get(GALLETA))
    respuesta.delete_cookie(GALLETA, path="/", secure=True, httponly=True, samesite="strict")


if centro.nombre == "simulacion":
    @app.post("/api/simulacion/reinicia", status_code=204)
    async def reinicia(persona: Persona = Depends(identificado)):
        centro.reinicia()
