"""Lo que se ejecuta, como root, en un equipo del aula.

No se lanza a mano ni se instala: agente.py lo envía por SSH (python3 -I -) con la orden en JSON:
  {"orden": "consulta"}                    quién hay
  {"orden": "ficha", "completa": true}     estado detallado; sin «completa», solo lo que cambia deprisa
  {"orden": "carpetas", "usuario": "smrv08"}   lo que ocupa cada carpeta de su /home
  {"orden": "apaga"|"reinicia", "avisados": ["smrv08"], "forzar": false}
  {"orden": "borra", "usuario": "smrv08"}      borra su carpeta de /home, para siempre

Contesta con líneas JSON que se van sumando; la última es {"fin": true}. Solo lee, salvo al
apagar, reiniciar y borrar un perfil. Lo que no se pueda averiguar va como null o no va: en la web ese dato no sale.

root y los usuarios que contengan «admin» no cuentan: ni se enseñan ni impiden apagar.
Aquí solo vale la biblioteca estándar: es el Python del equipo, no el del contenedor.
"""
import json
import os
import re
import shlex
import subprocess
import sys
import time

INTERPRETES = ("python", "bash", "sh", "dash", "perl", "node", "java", "ruby")
FALLO_CONOCIDO = {"casper-md5check.service"}      # resto del instalador: falla en todos y no importa
COLGADA = 3 * 3600                                # s de una actualización para darla por colgada
DISCO_LLENO, RAM_JUSTA = 0.90, 0.10
ESPERA_CARPETAS = 50                              # s: una carpeta con cientos de miles de ficheros tarda
# Por nivel: tamaño mínimo para nombrar una carpeta y cuántas como mucho. Las demás van juntas.
NIVELES = ((2**20, 25), (5 * 2**20, 12), (20 * 2**20, 8))

# Para saber cuándo se usó un perfil: aquí escriben servicios que arrancan con el equipo, sin que entre nadie.
SIN_USARLO = (".local/share/docker", ".local/share/systemd", ".config/systemd", ".cache/launchpadlib")
BORRANDO = ".borrando-"                            # /home/.borrando-smrv08-…: perfil a medio borrar
ESPERA_PARAR, ESPERA_BORRAR = 15, 25              # s


def manda(*orden, espera=5):
    """Salida de un programa, o "" si no está, falla o tarda."""
    try:
        r = subprocess.run(orden, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           timeout=espera, env={**os.environ, "LC_ALL": "C.UTF-8"})
        return r.stdout.decode("utf-8", "replace")
    except (OSError, subprocess.TimeoutExpired):
        return ""


def lee(ruta):
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except OSError:
        return ""


def numero(texto):
    try:
        return float(texto) if "." in str(texto) else int(texto)
    except (TypeError, ValueError):
        return None


def corto(login):
    """pepe@iesmhp.local, IESMHP\\pepe -> pepe"""
    return login.split("@")[0].split("\\")[-1].lower()


def de_administracion(usuario):
    return usuario == "root" or "admin" in usuario


# ── Quién hay ────────────────────────────────────────────────────────────────
def conexiones_rdp():
    """{uid: IP} de quien tiene ahora el escritorio remoto: tras iniciar sesión, la conexión es de un proceso suyo."""
    r = {}
    for linea in manda("ss", "-Htnp", "state", "established", "( sport = :3389 )").splitlines():
        campos = linea.split()
        for pid in re.findall(r"pid=(\d+)", linea):
            try:
                uid = os.stat(f"/proc/{pid}").st_uid
            except OSError:
                continue
            r[uid] = campos[3].rsplit(":", 1)[0].strip("[]").removeprefix("::ffff:") if len(campos) > 3 else ""
    return r


def sesiones():
    """Una por sesión. «como»: local, RDP, SSH o abierta (nadie la usa ahora)."""
    activa = manda("loginctl", "show-seat", "seat0", "-p", "ActiveSession", "--value").strip()
    rdp, ahora, monotono = conexiones_rdp(), time.time(), time.monotonic()
    r = []
    for linea in manda("loginctl", "list-sessions", "--no-legend").splitlines():
        if not linea.split():
            continue
        s = linea.split()[0]
        d = dict(x.split("=", 1) for x in manda(
            "loginctl", "show-session", s, *(y for p in ("Name", "User", "Class", "Type", "Seat", "State", "Remote",
                                                         "RemoteHost", "TimestampMonotonic") for y in ("-p", p))
        ).splitlines() if "=" in x)
        usuario, uid = corto(d.get("Name", "")), numero(d.get("User"))
        if not d.get("Class", "").startswith("user") or uid is None or d.get("State") == "closing" \
                or not usuario or de_administracion(usuario):
            continue
        ip = ""
        if s == activa:
            como = "local"
        elif d.get("Seat"):
            como = "abierta"                          # otro usuario ha cambiado de sesión
        elif d.get("Type") in ("wayland", "x11"):
            como, ip = ("RDP", rdp[uid]) if uid in rdp else ("abierta", "")
        elif d.get("Remote") == "yes":
            como, ip = "SSH", d.get("RemoteHost", "").removeprefix("::ffff:")
        else:
            continue
        inicio = numero(d.get("TimestampMonotonic"))
        r.append({"usuario": usuario, "como": como, "ip": ip,
                  "desde": round(ahora - (monotono - inicio / 1e6)) if inicio else None})
    return r


def perfiles():
    try:
        return sorted({corto(d.name) for d in os.scandir("/home") if d.is_dir(follow_symlinks=False)
                       and d.name != "lost+found" and not d.name.startswith(".") and not de_administracion(corto(d.name))})
    except OSError:
        return []


def gente(ses):
    """[{usuario, como: [...]}]: los que tienen sesión y los que solo tienen perfil (como vacío)."""
    r = {u: set() for u in perfiles()}
    for s in ses:
        r.setdefault(s["usuario"], set()).add(s["como"])
    return [{"usuario": u, "como": sorted(c)} for u, c in sorted(r.items())]


# ── Apagar y reiniciar ───────────────────────────────────────────────────────
def bloqueos():
    """Programas que impiden apagar: [{quien, motivo}]."""
    try:
        todos = json.loads(manda("busctl", "--json=short", "call", "org.freedesktop.login1", "/org/freedesktop/login1",
                                 "org.freedesktop.login1.Manager", "ListInhibitors"))["data"][0]
        return [{"quien": quien, "motivo": motivo} for que, quien, motivo, modo, _uid, _pid in todos
                if "shutdown" in que.split(":") and modo.startswith("block")]
    except (ValueError, KeyError, IndexError, TypeError):
        return []


def actualizando():
    """Segundos que lleva en marcha una instalación de paquetes, o None. La delata el cerrojo de dpkg."""
    inodos = set()
    for f in ("lock", "lock-frontend"):
        try:
            inodos.add(os.stat(f"/var/lib/dpkg/{f}").st_ino)
        except OSError:
            pass
    for linea in lee("/proc/locks").splitlines():
        m = re.search(r" (\d+) \w+:\w+:(\d+) ", linea)
        if m and int(m[2]) in inodos:
            try:
                arranque = float(lee(f"/proc/{m[1]}/stat").rsplit(")", 1)[1].split()[19]) / os.sysconf("SC_CLK_TCK")
                return max(0, round(float(lee("/proc/uptime").split()[0]) - arranque))
            except (IndexError, ValueError):
                return 0
    return 0 if any("fwupd" in b["quien"].lower() for b in bloqueos()) else None


def duracion(s):
    for divisor, uno, varios in ((86400, "día", "días"), (3600, "hora", "horas"), (60, "minuto", "minutos")):
        if s >= divisor:
            n = s // divisor
            return f"{n} {uno if n == 1 else varios}"
    return "un momento"


def texto_actualizando(s):
    return f"hay una actualización en marcha desde hace {duracion(s)}" + (" y parece colgada" if s > COLGADA else "")


def ordena(orden, avisados, forzar):
    """Apaga o reinicia si todos los que tienen sesión están avisados."""
    ses = sesiones()
    yield {"gente": gente(ses)}
    if any(s["usuario"] not in avisados for s in ses):
        yield {"resultado": "ocupado"}
        return
    lleva = actualizando()
    if lleva is not None:                             # ni forzando: dejaría los paquetes a medias
        yield {"resultado": "negado", "detalle": texto_actualizando(lleva), "forzable": False}
        return
    yield {"orden": True}                             # a partir de aquí puede cortarse la conexión
    try:
        r = subprocess.run(["systemctl", "poweroff" if orden == "apaga" else "reboot", *(["-i"] if forzar else [])],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=10)
    except subprocess.TimeoutExpired:
        yield {"resultado": "hecho"}
        return
    if r.returncode == 0:
        yield {"resultado": "hecho"}
        return
    b = bloqueos()
    yield {"resultado": "negado", "forzable": bool(b) and not forzar,
           "detalle": "lo impide " + " y ".join(f"{x['quien']} ({x['motivo']})" for x in b) if b
           else " ".join(r.stdout.decode("utf-8", "replace").split())[:200]}


# ── Ficha ────────────────────────────────────────────────────────────────────
def _cpu_total():
    campos = [int(x) for x in lee("/proc/stat").split("\n", 1)[0].split()[1:9]]
    return sum(campos), campos[3] + campos[4]


def _cpu_procesos():
    r = {}
    for p in os.listdir("/proc"):
        if p.isdigit():
            try:
                campos = lee(f"/proc/{p}/stat").rsplit(")", 1)[1].split()
                r[int(p)] = (int(campos[11]) + int(campos[12]), int(campos[21]))
            except (IndexError, ValueError):
                pass
    return r


def temperatura(nombres):
    for h in _lista("/sys/class/hwmon"):
        if lee(f"{h}/name") in nombres:
            t = numero(lee(f"{h}/temp1_input"))
            if t:
                return round(t / 1000)
    return None


def _lista(carpeta):
    try:
        return sorted(os.path.join(carpeta, x) for x in os.listdir(carpeta))
    except OSError:
        return []


def memoria():
    """Bytes. «disponible» suma lo que el ARC de ZFS devolvería: Linux no lo cuenta, y el equipo parecería lleno."""
    m = {k: int(v.split()[0]) * 1024 for k, v in (x.split(":", 1) for x in lee("/proc/meminfo").splitlines() if ":" in x)}
    if "MemTotal" not in m:
        return None
    arc = {}
    for linea in lee("/proc/spl/kstat/zfs/arcstats").splitlines()[2:]:
        campos = linea.split()
        if len(campos) == 3:
            arc[campos[0]] = int(campos[2])
    tam, total, libre = arc.get("size", 0), m["MemTotal"], m["MemFree"]
    cache = max(0, m.get("Buffers", 0) + m.get("Cached", 0) + m.get("SReclaimable", 0) - m.get("Shmem", 0))
    r = {"total": total, "libre": libre, "cache": cache, "programas": max(0, total - libre - cache - tam),
         "disponible": min(total, m.get("MemAvailable", libre) + max(0, tam - arc.get("c_min", 0))),
         "swap": m.get("SwapTotal", 0), "swap_usada": m.get("SwapTotal", 0) - m.get("SwapFree", 0), "arc": None}
    if arc:
        aciertos = arc.get("hits", 0) + arc.get("iohits", 0)
        lecturas = aciertos + arc.get("misses", 0)
        r["arc"] = {"usado": tam, "maximo": arc.get("c_max", 0), "aciertos": round(100 * aciertos / lecturas) if lecturas else None}
    return r


def graficas():
    nvidia = {}
    hay_nvidia, r = False, []
    tarjetas = [d for d in _lista("/sys/bus/pci/devices") if lee(f"{d}/class").startswith("0x03")]
    if any(lee(f"{d}/vendor") == "0x10de" for d in tarjetas):
        hay_nvidia = True
    if hay_nvidia:
        for linea in manda("nvidia-smi", "--format=csv,noheader,nounits", "--query-gpu=pci.bus_id,name,memory.total,"
                           "memory.used,utilization.gpu,temperature.gpu,driver_version").splitlines():
            c = [x.strip() for x in linea.split(",")]
            if len(c) == 7:
                nvidia[c[0].lower()[-10:]] = c[1:]
    for d in tarjetas:
        ranura = os.path.basename(d)
        try:
            controlador = os.path.basename(os.readlink(f"{d}/driver"))
        except OSError:
            controlador = None
        g = {"nombre": "", "vram": None, "vram_usada": None, "uso": None, "temp": None, "controlador": controlador}
        if n := nvidia.get(ranura.lower()[-10:]):
            g |= {"nombre": n[0], "vram": (numero(n[1]) or 0) * 2**20 or None, "vram_usada": (numero(n[2]) or 0) * 2**20,
                  "uso": numero(n[3]), "temp": numero(n[4]), "controlador": f"nvidia {n[5]}"}
        else:
            try:
                _, _, marca, modelo = shlex.split(manda("lspci", "-mm", "-s", ranura).splitlines()[0])[:4]
            except (IndexError, ValueError):
                marca, modelo = "", "Tarjeta gráfica"
            marca = next((x for x in ("NVIDIA", "AMD", "Intel", "VMware") if x.lower() in marca.lower()), marca)
            m = re.search(r"\[(.+)\]", modelo)
            g["nombre"] = f"{marca} {m[1] if m else modelo}".strip()
            g["vram"] = numero(lee(f"{d}/mem_info_vram_total"))             # amdgpu
            g["vram_usada"] = numero(lee(f"{d}/mem_info_vram_used"))
            g["uso"] = numero(lee(f"{d}/gpu_busy_percent"))
            for h in _lista(f"{d}/hwmon"):
                t = numero(lee(f"{h}/temp1_input"))
                g["temp"] = round(t / 1000) if t else None
        r.append(g)
    return r


def discos():
    r = []
    for linea in lee("/proc/mounts").splitlines():
        origen, punto, tipo = linea.split()[:3]
        if tipo == "zfs":
            if origen == punto.strip("/") or len(r) >= 8:      # la raíz del pool, sin datos
                continue
        elif tipo not in ("ext4", "ext3", "xfs", "btrfs") or not origen.startswith("/dev/") or origen.startswith("/dev/loop") \
                or any(x["origen"] == origen for x in r):
            continue
        try:
            v = os.statvfs(punto)
        except OSError:
            continue
        r.append({"punto": punto.replace("\\040", " "), "tipo": tipo, "origen": origen, "total": v.f_blocks * v.f_frsize,
                  "usado": (v.f_blocks - v.f_bfree) * v.f_frsize, "libre": v.f_bavail * v.f_frsize,
                  "pool": origen.split("/")[0] if tipo == "zfs" else None})
    return sorted(r, key=lambda x: x["punto"])


def pools():
    r = []
    for linea in manda("zpool", "list", "-Hp", "-o", "name,health,dedupratio").splitlines():
        nombre, salud, dedup = linea.split("\t")
        estado = manda("zpool", "status", nombre)
        p = {"nombre": nombre, "salud": salud, "dedup": numero(dedup.rstrip("x")), "revisando": "scrub in progress" in estado,
             "compresion": numero(manda("zfs", "get", "-Hp", "-o", "value", "compressratio", nombre).strip().rstrip("x")),
             "revision": None, "errores": None}
        if m := re.search(r"scrub repaired .* with (\d+) errors on (.+)", estado):
            p["errores"] = int(m[1])
            try:
                p["revision"] = round(time.mktime(time.strptime(m[2].strip(), "%a %b %d %H:%M:%S %Y")))
            except ValueError:
                pass
        if "errors:" in estado and "No known data errors" not in estado:
            p["errores"] = p["errores"] or 1
        r.append(p)
    return r


def nombre_de(uid):
    import pwd                                        # aquí, para que las pruebas vayan también en Windows
    try:
        return corto(pwd.getpwuid(uid).pw_name)
    except KeyError:
        return None                                   # p. ej., el de un contenedor


def _usuario(uid, vistos):
    if uid not in vistos:
        vistos[uid] = nombre_de(uid)
        if vistos[uid] and de_administracion(vistos[uid]):
            vistos[uid] = None
    return vistos[uid]


def programas(antes, despues, jiffies):
    """Los 5 que más memoria usan, juntando los procesos de un mismo programa y usuario. Solo el nombre, sin argumentos."""
    grupos, vistos, pagina = {}, {}, os.sysconf("SC_PAGE_SIZE")
    for pid, (cpu, rss) in sorted(despues.items(), key=lambda x: -x[1][1])[:60]:
        try:
            uid = os.stat(f"/proc/{pid}").st_uid
            programa = os.path.basename(os.readlink(f"/proc/{pid}/exe").removesuffix(" (deleted)"))
        except OSError:
            continue                                  # hilo del núcleo o ya terminado
        if programa.startswith(INTERPRETES):
            programa = lee(f"/proc/{pid}/comm") or programa
        # PSS: reparte lo compartido, y así sumar los procesos de un navegador no cuenta lo mismo varias veces.
        m = re.search(r"^Pss:\s+(\d+)", lee(f"/proc/{pid}/smaps_rollup"), re.M)
        g = grupos.setdefault((programa, uid), [0, 0])
        g[0] += int(m[1]) * 1024 if m else rss * pagina
        g[1] += max(0, cpu - antes.get(pid, (cpu, 0))[0])
    mayores = sorted(grupos.items(), key=lambda x: -x[1][0])[:5]
    return [{"nombre": n, "usuario": _usuario(u, vistos) if 1000 <= u < 60000 or u > 65535 else None, "memoria": mem,
             "cpu": round(100 * c / jiffies) if jiffies else 0} for (n, u), (mem, c) in mayores]


def version(texto):
    """La parte que se entiende: 1:7.0.16-dfsg-2ubuntu1 -> 7.0.16"""
    m = re.match(r"(?:\d+:)?(\d+(?:\.\d+)*)", texto)
    return m[1] if m else ""


def instalado():
    """Versión de algunos programas; "" si no está. None si no se puede saber."""
    paquetes = {}
    for linea in manda("dpkg-query", "-W", "-f", "${db:Status-Abbrev}|${Package}|${Version}\n",
                       "dpkg", "virtualbox*", "code", "flatpak").splitlines():
        estado, nombre, v = linea.split("|")
        if estado.startswith("ii"):
            paquetes[nombre] = version(v)
    if "dpkg" not in paquetes:
        return None
    vmware = re.search(r"Workstation\s+(?:Pro\s+)?(\S+)", manda("vmware", "--version"))      # no es un paquete
    snap = re.search(r"^version:\s*['\"]?([^\s'\"]+)", lee("/snap/code/current/meta/snap.yaml"), re.M)
    return {"vmware": vmware[1] if vmware else "",
            "virtualbox": next((v for n, v in paquetes.items() if re.fullmatch(r"virtualbox(-\d[\d.]*)?", n)), ""),
            "vscode": paquetes.get("code") or (version(snap[1]) if snap else ""),
            "flatpak": paquetes.get("flatpak", ""), "flatpak_apps": len(_lista("/var/lib/flatpak/app"))}


def avisos(f):
    """[{grave, texto}] con lo que no está bien."""
    r = []

    def pon(texto, grave=False):
        r.append({"grave": grave, "texto": texto})
    lleva = actualizando()
    if lleva is not None:
        t = texto_actualizando(lleva)
        pon(f"{t[0].upper()}{t[1:]}: no se puede apagar hasta que acabe.", lleva > COLGADA)
    else:
        for b in bloqueos():
            pon(f"{b['quien']} impide apagar: {b['motivo']}.")
        if manda("dpkg", "--audit", espera=8).strip():
            pon("Tiene paquetes a medio instalar.", True)
    for d in f["discos"]:
        if d["total"] and d["usado"] / d["total"] > DISCO_LLENO:
            pon(f"{d['punto']} está casi lleno.", True)
    for p in f["pools"]:
        if p["salud"] != "ONLINE" or p["errores"]:
            pon(f"ZFS: el disco de {p['nombre']} tiene problemas ({p['salud']}).", True)
    m = f["ram"]
    if m and m["disponible"] / m["total"] < RAM_JUSTA:
        pon("Queda poca memoria.", True)
    for g in f["graficas"]:
        if not g["controlador"] or ("NVIDIA" in g["nombre"].upper() and g["controlador"] == "nouveau"):
            pon(f"{g['nombre']}: falta su controlador.", True)
    fallan = [x.split()[0] for x in manda("systemctl", "--failed", "--no-legend", "--plain").splitlines() if x.split()]
    fallan = [x.removesuffix(".service") for x in fallan if x not in FALLO_CONOCIDO]
    if fallan:
        pon(("Servicio que falla: " if len(fallan) == 1 else "Servicios que fallan: ") + ", ".join(fallan[:5]) + ".")
    if restos():
        pon("Se está borrando un perfil." if borrando()
            else "Quedan restos de un perfil que no se terminó de borrar. Se quitarán al borrar otro.")
    if os.path.exists("/run/reboot-required"):
        pon("Hay que reiniciarlo para terminar una actualización.")
    if not os.path.exists("/etc/krb5.keytab"):
        pon("No está unido al dominio: no se puede entrar con el usuario del centro.")
    return sorted(r, key=lambda x: not x["grave"])


def ficha(completa):
    (t0, libre0), p0 = _cpu_total(), _cpu_procesos() if completa else {}
    time.sleep(0.5)
    (t1, libre1), p1 = _cpu_total(), _cpu_procesos() if completa else {}
    total = t1 - t0
    f = {"sesiones": sesiones(), "perfiles": perfiles(), "ram": memoria(), "graficas": graficas(),
         "cpu": {"uso": round(100 * (1 - (libre1 - libre0) / total)) if total else 0, "hilos": os.cpu_count(),
                 "temp": temperatura(("k10temp", "coretemp", "zenpower"))}}
    if completa:
        so = dict(x.split("=", 1) for x in lee("/etc/os-release").splitlines() if "=" in x)
        modelo = re.search(r"model name\s*:\s*(.+)", lee("/proc/cpuinfo"))
        f |= {"discos": discos(), "pools": pools(), "programas": programas(p0, p1, total), "instalado": instalado(),
              "sistema": {"so": so.get("PRETTY_NAME", "").strip('"'), "nucleo": os.uname().release,
                          "encendido": round(time.time() - float(lee("/proc/uptime").split()[0])),
                          "cpu": re.sub(r"\((R|TM)\)| \d+-Core Processor| CPU @.*", "", modelo[1]).strip() if modelo else ""}}
        f["avisos"] = avisos(f)
    return f


# ── Carpetas de un usuario ───────────────────────────────────────────────────
def arbol(salida, raiz):
    """De la salida de «du -0» a {nombre, tam, hijas, otras: cuántas sin nombrar, tam_otras, sueltos: en ficheros}."""
    tam, hijas = {}, {}
    for linea in salida.split("\0"):
        bytes_, _, ruta = linea.partition("\t")
        if ruta:
            tam[ruta] = int(bytes_)
            hijas.setdefault(os.path.dirname(ruta), []).append(ruta)

    def nodo(ruta, nivel):
        r = {"nombre": os.path.basename(ruta), "tam": tam[ruta]}
        if nivel == len(NIVELES):
            return r
        minimo, cuantas = NIVELES[nivel]
        todas = sorted(hijas.get(ruta, []), key=lambda x: -tam[x])
        vistas = [h for h in todas[:cuantas] if tam[h] >= minimo]
        suma = sum(tam[h] for h in todas)
        return r | {"hijas": [nodo(h, nivel + 1) for h in vistas], "otras": len(todas) - len(vistas),
                    "tam_otras": suma - sum(tam[h] for h in vistas), "sueltos": max(0, tam[ruta] - suma)}
    return nodo(raiz, 0) if raiz in tam else None


def suyas(usuario):
    return [] if de_administracion(usuario) else [
        d.path for d in os.scandir("/home") if corto(d.name) == usuario and d.is_dir(follow_symlinks=False)]


def mas_reciente(fechas):
    """La mayor de una lista de fechas (segundos), sin las del futuro: un reloj mal puesto las deja. 0 si no hay."""
    limite = time.time() + 86400
    return int(max((t for t in map(float, fechas.split()) if t < limite), default=0))


def carpetas(usuario):
    """Lo que ocupa en disco, ya comprimido, y la fecha de su fichero más reciente. Solo nombres de carpetas, no de ficheros.

    Sin molestar: nice e ionice.
    """
    rutas = suyas(usuario)
    if not rutas:
        return {"carpetas": None, "motivo": "no_tiene"}
    limite = time.monotonic() + ESPERA_CARPETAS

    def lanza(*orden):
        return subprocess.Popen(["nice", "-n19", "ionice", "-c3", *orden], stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def termina(p):
        try:
            return p.communicate(timeout=max(0.1, limite - time.monotonic()))[0].decode("utf-8", "replace")
        except subprocess.TimeoutExpired:
            p.kill()
            p.communicate()
            return None
    fuera = [x for c in SIN_USARLO for x in ("-path", f"{rutas[0]}/{c}", "-prune", "-o")]
    fechas = lanza("find", rutas[0], "-xdev", *fuera, "-type", "f", "-printf", "%T@\n")
    salida = termina(lanza("du", "-x0", "-B1", f"--max-depth={len(NIVELES)}", "--", rutas[0]))
    fechas = termina(fechas)
    if salida is None:
        return {"carpetas": None, "motivo": "tiempo"}
    a = arbol(salida, rutas[0])
    if not a:
        return {"carpetas": None, "motivo": "no_tiene"}
    return {"carpetas": a, "reciente": None if fechas is None else mas_reciente(fechas)}


# ── Borrar un perfil ─────────────────────────────────────────────────────────
def restos():
    return sorted(d.path for d in os.scandir("/home") if d.name.startswith(BORRANDO) and d.is_dir(follow_symlinks=False))


def borrando():
    return "active" in manda("systemctl", "is-active", "iac-borra-perfil-*").split()


def procesos_de(uid):
    """Nombres de los programas que tiene en marcha."""
    r = set()
    for p in os.listdir("/proc"):
        try:
            if p.isdigit() and os.stat(f"/proc/{p}").st_uid == uid:
                r.add(lee(f"/proc/{p}/comm"))
        except OSError:
            pass
    return r - {""}


def montado_en(carpeta):
    """Unidades conectadas en la carpeta o dentro: borrar sus ficheros sería borrar los de otro sitio, como el NAS."""
    puntos = (re.sub(r"\\(\d{3})", lambda m: chr(int(m[1], 8)), x.split()[4]) for x in lee("/proc/self/mountinfo").splitlines())
    return [p for p in puntos if p == carpeta or p.startswith(carpeta + "/")]


def borra(usuario):
    """Borra para siempre la carpeta de quien no tiene nada abierto. Ante cualquier duda, no toca nada.

    Primero le cambia el nombre: desde ese momento ya no tiene perfil, aunque borrar los ficheros tarde o se corte.
    """
    def no(detalle):
        return {"resultado": "negado", "detalle": detalle}
    rutas = suyas(usuario)
    if len(rutas) != 1:
        yield no("tiene más de una carpeta en /home" if rutas else "no tiene carpeta en /home")
        return
    carpeta = rutas[0]
    uid = os.stat(carpeta, follow_symlinks=False).st_uid
    duenno = nombre_de(uid) or usuario                # si el dominio no responde, vale el nombre de la carpeta
    if uid < 1000 or duenno != usuario:
        yield no(f"{carpeta} no es suya, sino de {duenno}")
        return
    ses = [s for s in sesiones() if s["usuario"] == usuario]
    if ses:
        yield {"gente": gente(ses), "resultado": "ocupado"}
        return
    if "vmware-vmx" in procesos_de(uid):
        yield no("tiene máquinas virtuales en marcha")
        return
    # Docker deja a cada usuario con servicios en marcha aunque no haya entrado. Al volver a entrar se activan solos.
    if procesos_de(uid):
        manda("loginctl", "disable-linger", str(uid))
        manda("systemctl", "stop", f"user@{uid}.service", espera=ESPERA_PARAR)
    if quedan := procesos_de(uid):
        yield no("tiene programas en marcha: " + ", ".join(sorted(quedan)[:5]))
        return
    if puntos := montado_en(carpeta):
        yield no(f"hay otra unidad conectada en {puntos[0]}")
        return
    marca = f"{usuario}-{int(time.time())}"
    apartada = f"/home/{BORRANDO}{marca}"
    try:
        os.rename(carpeta, apartada)
    except OSError as e:
        yield no(f"no se puede quitar la carpeta: {e.strerror}")
        return
    # Como servicio, sigue aunque se corte la conexión. --one-file-system: otra barrera para no salir de /home.
    # De paso, los restos de un borrado que se cortó, si no hay otro en marcha.
    quitar = [apartada] if borrando() else restos()
    unidad = f"iac-borra-perfil-{marca}.service"
    try:
        r = subprocess.run(["systemd-run", "--quiet", "--collect", f"--unit={unidad}", "-p", "Nice=10", "--",
                            "rm", "-rf", "--one-file-system", "--", *quitar],
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
        lanzado = r.returncode == 0
    except subprocess.TimeoutExpired:
        lanzado = True                                # puede haber empezado: ya no se puede devolver
    except OSError:
        lanzado = False
    if not lanzado:
        os.rename(apartada, carpeta)
        yield no("no se ha podido empezar a borrar")
        return
    yield {"orden": True, "resultado": "hecho", "acabado": False}
    limite = time.monotonic() + ESPERA_BORRAR
    while os.path.exists(apartada) and time.monotonic() < limite:
        activo = manda("systemctl", "is-active", unidad).strip() == "active"
        if not activo:
            if os.path.exists(apartada):
                yield {"incompleto": True}
            break
        time.sleep(0.5)
    yield {"acabado": not os.path.exists(apartada)}


def principal(peticion):
    orden = peticion["orden"]
    if orden == "ficha":
        respuestas = [{"ficha": ficha(peticion.get("completa", False))}]
    elif orden == "consulta":
        respuestas = [{"gente": gente(sesiones())}]
    elif orden == "carpetas":
        respuestas = [carpetas(peticion["usuario"])]
    elif orden == "borra":
        respuestas = borra(peticion["usuario"])
    elif orden in ("apaga", "reinicia"):
        respuestas = ordena(orden, set(peticion.get("avisados", [])), peticion.get("forzar", False))
    else:
        respuestas = []
    for r in respuestas:
        print(json.dumps(r), flush=True)
    print('{"fin": true}', flush=True)


if __name__ == "__main__":
    principal(json.loads(sys.argv[1]))
