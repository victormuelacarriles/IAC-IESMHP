#!/usr/bin/env python3
# =============================================================================
#  1g-BuscaClave.py  —  ¿qué equipos de la red publican una clave de profesor?
#
#  Lo usan los alumnos (1g-ModoRDPalumno.sh), para encontrar al profesor, y el
#  propio profesor (1f-ModoRDPprofesor.sh), para comprobar que solo él la publica.
#
#  Uso:  python3 -I 1g-BuscaClave.py [--alumno] <puerto> [IP...]
#    Sin IPs: recorre la red de la interfaz de salida (como mucho, su /24).
#    --alumno: se presenta como alumno; el equipo del profesor lo apunta.
#  Imprime una línea «IP clave» por cada equipo que publica una clave válida.
# =============================================================================
import concurrent.futures
import http.client
import ipaddress
import json
import re
import subprocess
import sys

ESPERA = 1.5          # segundos por equipo
A_LA_VEZ = 128
CLAVE = re.compile(r"ssh-ed25519 [A-Za-z0-9+/]{60,80}={0,2}")   # sin opciones ni comentario


def red_local():
    """(mi IP, equipos de mi red), según la ruta por defecto."""
    ruta = json.loads(subprocess.check_output(["ip", "-j", "-4", "route", "show", "default"]))
    ruta.sort(key=lambda r: r.get("metric", 0))
    dispositivo = ruta[0]["dev"]
    datos = json.loads(subprocess.check_output(["ip", "-j", "-4", "addr", "show", "dev", dispositivo]))
    direcciones = [a for a in datos[0]["addr_info"] if a["scope"] == "global"]
    mia = ruta[0].get("prefsrc") or direcciones[0]["local"]
    prefijo = next(a["prefixlen"] for a in direcciones if a["local"] == mia)
    red = ipaddress.ip_network(f"{mia}/{max(prefijo, 24)}", strict=False)
    return [str(ip) for ip in red.hosts()]


def clave_de(ip, puerto, agente):
    conexion = http.client.HTTPConnection(ip, puerto, timeout=ESPERA)
    try:
        conexion.request("GET", "/clave.pub", headers={"User-Agent": agente})
        respuesta = conexion.getresponse()
        texto = respuesta.read(1024).decode("ascii", "replace").strip()
        if respuesta.status == 200 and CLAVE.fullmatch(texto):
            return ip, texto
    except (OSError, http.client.HTTPException):
        pass
    finally:
        conexion.close()
    return None


def main():
    argumentos = sys.argv[1:]
    agente = "IAC-vigila"
    if argumentos and argumentos[0] == "--alumno":
        agente = "IAC-alumno"
        argumentos.pop(0)
    puerto, ips = int(argumentos[0]), argumentos[1:] or red_local()
    with concurrent.futures.ThreadPoolExecutor(A_LA_VEZ) as grupo:
        for hallada in grupo.map(lambda ip: clave_de(ip, puerto, agente), ips):
            if hallada:
                print(*hallada, flush=True)


main()
