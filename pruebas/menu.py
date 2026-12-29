"""Maneja un programa de terminal: espera un texto, escribe una respuesta.
Uso: menu.py guion.txt orden...

Cada línea del guion es «texto esperado => respuesta». {HOME} es la carpeta personal, \\c es
Ctrl+C y una \\ al final evita el Enter. Guarda las pantallas en $SALIDA (por defecto,
salida-menu/) y termina con error si algo esperado no aparece."""
import fcntl, os, pty, re, select, struct, sys, termios, time

guion = [l.rstrip("\n").replace("{HOME}", os.environ["HOME"]).split(" => ") for l in open(sys.argv[1], encoding="utf8") if " => " in l]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 60, 130, 0, 0))
SALIDA = os.environ.get("SALIDA", "salida-menu")
os.makedirs(SALIDA, exist_ok=True)


def plano(b):
    t = b.decode("utf8", "replace")
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[()].", "", t)


def leer(hasta, plazo):
    b, fin = b"", time.time() + plazo
    while time.time() < fin:
        if select.select([fd], [], [], 0.2)[0]:
            try:
                b += os.read(fd, 65536)
            except OSError:
                return b, hasta is None
        if hasta and hasta in plano(b):
            return b, True
    return b, False


fallos = 0
for i, (esperado, respuesta) in enumerate(guion):
    b, bien = leer(esperado, 45)
    open(f"{SALIDA}/{i:02}.ans", "wb").write(b)
    print(f"{'ok ' if bien else 'MAL'} {i:02} espera «{esperado}» -> «{respuesta}»", flush=True)
    if not bien:
        print(plano(b)[-1800:])
        fallos = 1
        break
    time.sleep(0.15)
    os.write(fd, respuesta.replace("\\e", "\x1b").replace("\\c", "\x03").replace("\\", "").encode() + (b"" if respuesta.endswith("\\") else b"\n"))
b, _ = leer(None, 5 if fallos else 12)
open(f"{SALIDA}/99.ans", "wb").write(b)
print("fin:", plano(b)[-300:].strip())
sys.exit(fallos)
