#!/usr/bin/env python3
# =============================================================================
#  1f-PublicaClave.py  —  carpeta de solo lectura con la clave del profesor
#
#  La lanza 1f-ModoRDPprofesor.sh como root. Publica por HTTP, sin contraseña,
#  UN fichero (clave.pub) y nada más: no hay forma de escribir ni de salir de ahí.
#  El puerto es menor que 1024: en un equipo en modo RDP solo puede abrirlo root,
#  así que un alumno no puede publicar otra clave desde su terminal.
#  Tras abrir el puerto deja de ser root (pasa a ser <uid>).
#
#  Además apunta qué alumnos la consultan: <dir_alumnos>/<IP>, con la hora de la
#  última consulta. Así sabe 1f-RecogeCapturas.py qué equipos hay.
#
#  Uso: python3 -I 1f-PublicaClave.py <puerto> <clave.pub> <dir_alumnos> <uid> <gid>
# =============================================================================
import http.server
import ipaddress
import os
import pathlib
import sys

puerto = int(sys.argv[1])
clave = pathlib.Path(sys.argv[2]).read_bytes()
alumnos = pathlib.Path(sys.argv[3])
uid, gid = int(sys.argv[4]), int(sys.argv[5])
INDICE = b'<!doctype html><title>Clave del profesor</title><a href="clave.pub">clave.pub</a>\n'


class Carpeta(http.server.BaseHTTPRequestHandler):
    timeout = 5
    server_version = "IAC"
    sys_version = ""

    def do_GET(self):
        contenido, tipo = {"/": (INDICE, "text/html"),
                           "/clave.pub": (clave, "text/plain")}.get(self.path, (None, None))
        if contenido is None:
            self.send_error(404)
            return
        if self.headers.get("User-Agent") == "IAC-alumno":
            (alumnos / str(ipaddress.ip_address(self.client_address[0]))).touch()
        self.send_response(200)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(contenido)))
        self.end_headers()
        self.wfile.write(contenido)

    def log_message(self, *_):
        pass


http.server.ThreadingHTTPServer.request_queue_size = 128   # toda el aula a la vez
servidor = http.server.ThreadingHTTPServer(("0.0.0.0", puerto), Carpeta)
os.setgroups([])
os.setgid(gid)
os.setuid(uid)
servidor.serve_forever()
