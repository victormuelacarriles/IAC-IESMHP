"""Lo único que habla con los equipos: ping, puerto de escritorio remoto y Wake-on-LAN.

No necesita root: el ping usa un socket ICMP sin privilegios (net.ipv4.ping_group_range).
"""
import asyncio
import ipaddress
import os
import socket
import struct

PUERTO_RDP = 3389
PUERTO_WOL = 9
PREFIJO_RED = 24


def _suma(datos: bytes) -> int:
    s = sum(struct.unpack(f"!{len(datos) // 2}H", datos))
    s = (s >> 16) + (s & 0xFFFF)
    return ~(s + (s >> 16)) & 0xFFFF


async def ping(ips: list[str], espera: float = 1.5) -> set[str]:
    """Las IP que responden. Se pregunta a todas a la vez, con una sola espera."""
    if not ips:
        return set()
    bucle = asyncio.get_running_loop()
    faltan, responden = set(ips), set()
    marca = os.urandom(8)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_ICMP) as s:
        s.setblocking(False)
        for n, ip in enumerate(ips, 1):
            cuerpo = struct.pack("!HH", 0, n) + marca
            try:
                s.sendto(struct.pack("!BBH", 8, 0, _suma(b"\x08\x00" + cuerpo)) + cuerpo, (ip, 0))
            except OSError:
                continue               # sin ruta hasta ese equipo: no responde
        try:
            async with asyncio.timeout(espera):
                while faltan:
                    datos, (ip, _) = await bucle.sock_recvfrom(s, 256)
                    if datos[:1] == b"\0" and datos[8:16] == marca and ip in faltan:
                        faltan.discard(ip)
                        responden.add(ip)
        except (TimeoutError, OSError):
            pass
    return responden


async def rdp_abierto(ip: str) -> bool:
    try:
        async with asyncio.timeout(2):
            _, w = await asyncio.open_connection(ip, PUERTO_RDP)
    except (TimeoutError, OSError):
        return False
    w.close()
    return True


def difusion(ip: str) -> str:
    """10.0.72.125 -> 10.0.72.255: la señal tiene que salir hacia la red del equipo."""
    return str(ipaddress.ip_network(f"{ip}/{PREFIJO_RED}", strict=False).broadcast_address)


def envia_wol(mac: str, ip: str):
    paquete = b"\xff" * 6 + bytes.fromhex(mac.replace(":", "").replace("-", "")) * 16
    if len(paquete) != 102:
        raise ValueError(f"MAC incorrecta: {mac}")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.sendto(paquete, (difusion(ip), PUERTO_WOL))
