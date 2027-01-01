"""Módulo «encendido»: ver el estado de los equipos en vivo, encenderlos y, los profesores, apagarlos y borrar perfiles."""
import asyncio
import json

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

from ..comun import (directorio, equipos_a_cargo, equipos_de, gente, identificado, ip_de, maquinas, persona_de,
                     registro)
from ..gente import TEXTOS, borrable, solo_de
from ..sesiones import GALLETA
from ..tablero import SE_PUEDE_APAGAR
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


class Apagado(BaseModel):
    equipos: list[str] = Field(min_length=1, max_length=100)
    # Por equipo, los usuarios que se han enseñado al profesor antes de confirmar.
    avisados: dict[str, list[str]] = Field(default={}, max_length=100)
    reiniciar: bool = False
    # Equipos en los que un programa lo impedía y el profesor ha decidido seguir.
    forzar: list[str] = Field(default=[], max_length=100)


@rutas.post("/apaga")
async def apaga(datos: Apagado, peticion: Request, persona: Persona = Depends(identificado)):
    """Apaga o reinicia los equipos donde no haya más gente que la avisada; de los demás, dice quién hay."""
    orden = "REINICIAR" if datos.reiniciar else "APAGAR"
    pedidos = list(dict.fromkeys(datos.equipos))
    if not set(pedidos) <= set(equipos_a_cargo(persona)):
        registro.warning("%s denegado usuario=%s ip=%s", orden, persona.usuario, ip_de(peticion))
        raise HTTPException(403, "No puedes apagar alguno de esos equipos.")
    respuestas = await asyncio.gather(*(
        maquinas.apaga(e, datos.avisados.get(e, []), datos.reiniciar, e in datos.forzar) for e in pedidos))
    apagando, ocupados, fallidos = [], {}, {}
    for e, r in zip(pedidos, respuestas):
        resultado = r.get("resultado")
        if resultado == "hecho":
            apagando.append(e)
            echados = [g["usuario"] for g in r["gente"] if g["como"]]
            registro.info("%s%s usuario=%s ip=%s equipo=%s%s con_sesion=%s", orden, " forzado" if e in datos.forzar else "",
                          persona.usuario, ip_de(peticion), e, "" if maquinas.es_real(e) else " (simulado)",
                          ",".join(echados) or "-")
        elif resultado == "ocupado":
            ocupados[e] = [g for g in gente.con_nombre(r["gente"]) if g["como"]]
            gente.apunta(e, r)
        elif resultado != "ya":
            motivo = r.get("detalle") or TEXTOS.get(r.get("error", ""), "no se ha podido")
            fallidos[e] = {"motivo": motivo, "forzable": r.get("forzable", False)}
            registro.warning("%s usuario=%s equipo=%s no se ha podido: %s", orden, persona.usuario, e, motivo)
    return {"apagando": apagando, "ocupados": ocupados, "fallidos": fallidos}


def _permite_ver(equipo: str, persona: Persona) -> bool:
    """Un profesor, los equipos de sus aulas; un alumno, el suyo. Devuelve si puede ver también a los demás usuarios."""
    a_cargo = equipo in equipos_a_cargo(persona)
    if not a_cargo and equipo not in equipos_de(persona):
        raise HTTPException(403, "No puedes ver ese equipo.")
    if maquinas.tablero.estado(equipo) not in SE_PUEDE_APAGAR:
        raise HTTPException(409, "El equipo ya no está encendido.")
    return a_cargo


@rutas.get("/ficha/{equipo}")
async def ficha(equipo: str, completa: bool = False, persona: Persona = Depends(identificado)):
    """Estado detallado de un equipo encendido. Se le pregunta a él en el momento; no se guarda."""
    a_cargo = _permite_ver(equipo, persona)
    r = await maquinas.ficha(equipo, completa)
    if "ficha" not in r:
        raise HTTPException(502, f"{equipo} {TEXTOS.get(r.get('error', ''), 'no ha respondido lo esperado')}.")
    gente.apunta_ficha(equipo, r["ficha"])
    f = gente.con_nombres(r["ficha"])
    return f if a_cargo else solo_de(f, persona.usuario)


@rutas.get("/carpetas/{equipo}/{usuario}")
async def carpetas(equipo: str, usuario: str, peticion: Request, persona: Persona = Depends(identificado)):
    """Lo que ocupa cada carpeta de un usuario en un equipo. Queda apuntado quién lo mira."""
    if not _permite_ver(equipo, persona) and usuario != persona.usuario:
        raise HTTPException(403, "Solo puedes ver tus carpetas.")
    registro.info("CARPETAS usuario=%s ip=%s equipo=%s de=%s", persona.usuario, ip_de(peticion), equipo, usuario[:64])
    r = await maquinas.carpetas(equipo, usuario)
    if r.get("carpetas"):
        return r["carpetas"] | {"reciente": r.get("reciente")}
    if r.get("motivo") == "no_tiene":
        raise HTTPException(404, "No tiene carpeta en este equipo.")
    if r.get("motivo") == "tiempo":
        raise HTTPException(504, "Tiene tantos archivos que no ha dado tiempo a sumarlos.")
    raise HTTPException(502, f"{equipo} {TEXTOS.get(r.get('error', ''), 'no ha respondido lo esperado')}.")


class Borrado(BaseModel):
    equipo: str
    usuario: str = Field(max_length=64)
    confirmacion: str = Field(max_length=64)       # el usuario, escrito a mano por el profesor


@rutas.post("/borra-perfil")
async def borra_perfil(datos: Borrado, peticion: Request, persona: Persona = Depends(identificado)):
    """Borra para siempre la carpeta de quien no sea profesor en un equipo. Solo un profesor y en sus aulas."""
    objetivo = directorio.personas.get(datos.usuario)
    a_quien = f"equipo={datos.equipo[:20]!r} de={datos.usuario!r}{'' if objetivo else ' (no está en la lista)'}"
    if datos.equipo not in equipos_a_cargo(persona) or not borrable(datos.usuario, objetivo):
        registro.warning("BORRAR PERFIL denegado usuario=%s ip=%s %s", persona.usuario, ip_de(peticion), a_quien)
        raise HTTPException(403, "No se puede borrar el perfil de un profesor, ni en equipos que no sean de tus aulas.")
    if datos.confirmacion.strip().lower() != datos.usuario:
        raise HTTPException(400, "El usuario escrito no coincide. No se ha borrado nada.")
    _permite_ver(datos.equipo, persona)
    registro.info("BORRAR PERFIL usuario=%s ip=%s %s%s", persona.usuario, ip_de(peticion), a_quien,
                  "" if maquinas.es_real(datos.equipo) else " (simulado)")
    r = await maquinas.borra(datos.equipo, datos.usuario)
    resultado = r.get("resultado")
    registro.info("BORRAR PERFIL %s: %s", a_quien, {k: v for k, v in r.items() if k != "gente"})
    if resultado == "hecho":
        return {"acabado": r.get("acabado", False), "incompleto": r.get("incompleto", False)}
    if resultado == "ocupado":
        raise HTTPException(409, f"{datos.usuario} tiene la sesión abierta en {datos.equipo}. No se ha borrado nada.")
    if resultado == "negado":
        raise HTTPException(409, f"No se ha borrado nada: {r.get('detalle') or 'el equipo no lo permite'}.")
    raise HTTPException(502, f"{datos.equipo} {TEXTOS.get(r.get('error', ''), 'no ha respondido lo esperado')}. "
                             "Mira en su ficha si el perfil sigue ahí.")


@rutas.get("/eventos")
async def eventos(peticion: Request, persona: Persona = Depends(identificado)):
    galleta = peticion.cookies.get(GALLETA)
    tablero = maquinas.tablero

    async def emite():
        a_cargo = set(equipos_a_cargo(persona))
        suscripcion = tablero.suscribe(a_cargo)
        try:
            yield f"data: {json.dumps(tablero.foto(equipos_de(persona), a_cargo))}\n\n"
            while True:
                cambiados = await suscripcion.espera(LATIDO)
                actual = persona_de(galleta)
                if not actual:
                    return
                cambiados &= set(equipos_de(actual))
                a_cargo = suscripcion.con_gente = set(equipos_a_cargo(actual))
                yield f"data: {json.dumps(tablero.foto(sorted(cambiados), a_cargo))}\n\n" if cambiados else ": latido\n\n"
        finally:
            tablero.olvida(suscripcion)

    return StreamingResponse(emite(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
