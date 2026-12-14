#!/usr/bin/env python3
# =============================================================================
#  1d-BindAD.py  —  comprobación de credenciales contra el Directorio Activo
#
#  Lo usa 1d-ModoRDPusuario.sh para validar al alumno con un BIND LDAP SIMPLE
#  usuario@iesmhp.local, en Python puro (el Live no trae ldap3 ni ldap-utils).
#  Se usan IPs de los DC y el UPN: no hace falta DNS del dominio. En cada DC se
#  prueba LDAPS (636) y, si no, LDAP (389).
#
#  Uso:   python3 -I 1d-BindAD.py <usuario@dominio> <DC1> [DC2 ...]
#         (la contraseña se pasa por STDIN, nunca por la línea de comandos).
#  Imprime una línea con el servidor y el diagnóstico del AD (data 52e, ...).
#  Códigos de salida:
#     0  credenciales válidas
#     1  credenciales incorrectas (resultCode 49: usuario/contraseña, cuenta
#        bloqueada/caducada... el motivo va en el «data XXX» del mensaje)
#     3  el DC rechaza por otro resultCode
#     2  ningún DC responde
# =============================================================================
import socket, ssl, sys

usuario, servidores = sys.argv[1], sys.argv[2:]
pw = sys.stdin.buffer.read()


def L(n):
    if n < 0x80:
        return bytes([n])
    b = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(b)]) + b


def T(t, v):
    return bytes([t]) + L(len(v)) + v


# LDAPMessage { messageID 1, BindRequest [APPLICATION 0] { version 3, name, simple [0] } }
PETICION = T(0x30, T(0x02, b"\x01") +
             T(0x60, T(0x02, b"\x03") + T(0x04, usuario.encode()) + T(0x80, pw)))


def lee(f, n):
    d = f.read(n)
    if len(d) != n:
        raise EOFError("respuesta cortada")
    return d


def tlv(b, i):
    t, n = b[i], b[i + 1]
    i += 2
    if n & 0x80:
        k = n & 0x7F
        n = int.from_bytes(b[i:i + k], "big")
        i += k
    return t, b[i:i + n], i + n


def bind(ip, puerto, con_tls):
    s = socket.create_connection((ip, puerto), timeout=3)
    try:
        if con_tls:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            s = ctx.wrap_socket(s)
        s.sendall(PETICION)
        f = s.makefile("rb")
        cab = lee(f, 2)
        n = cab[1]
        if n & 0x80:
            n = int.from_bytes(lee(f, n & 0x7F), "big")
        cuerpo = lee(f, n)
        _, _, i = tlv(cuerpo, 0)                 # messageID
        t, op, _ = tlv(cuerpo, i)
        if t != 0x61:                            # BindResponse
            raise ValueError("respuesta LDAP inesperada (0x%02x)" % t)
        _, rc, i = tlv(op, 0)                    # resultCode
        _, _, i = tlv(op, i)                     # matchedDN
        _, diag, _ = tlv(op, i)                  # diagnosticMessage
        return int.from_bytes(rc, "big"), diag.decode("utf-8", "replace").strip("\x00 ")
    finally:
        s.close()


ultimo = "sin controladores"
for ip in servidores:
    for puerto, con_tls in ((636, True), (389, False)):
        try:
            rc, diag = bind(ip, puerto, con_tls)
        except Exception as e:
            ultimo = "%s:%d %s: %s" % (ip, puerto, type(e).__name__, e)
            continue
        print("%s:%d%s resultado=%d %s" % (ip, puerto, " (TLS)" if con_tls else "", rc, diag))
        sys.exit(0 if rc == 0 else (1 if rc == 49 else 3))
print("Ningún controlador responde (último: %s)" % ultimo)
sys.exit(2)
