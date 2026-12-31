#!/usr/bin/env bash
# Prueba scripts/copias de principio a fin: sudo pruebas/copias.sh
# Usa las rutas de verdad (/workspace y /copias) y un usuario «node»: es para una máquina
# de usar y tirar, como las de GitHub. No empieza si esas carpetas ya existen.
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Hace falta ser root: sudo $0"; exit 1; }
for d in /workspace /copias; do
  if [ -e "$d" ]; then echo "Ya existe $d: no se toca nada."; exit 1; fi
done
guion="$(cd "$(dirname "$0")/.." && pwd)/scripts/copias"
trap 'rm -rf /workspace /copias' EXIT
id node >/dev/null 2>&1 || useradd -m node
install -d -o node -g node /workspace

copias() { bash "$guion" "$@"; }
node() { setpriv --reuid=node --regid=node --init-groups -- bash -c "$1"; }
fallos=0
comprobar() { # texto, orden...
  local texto="$1"
  shift
  if "$@"; then echo "ok   $texto"; else echo "MAL  $texto"; fallos=1; fi
}
# shellcheck disable=SC2329 # la llama comprobar
dice() { grep -qF -- "$1" <<<"$2"; }
primera() { copias listar | tail -1 | cut -d'|' -f1; }

comprobar "un proyecto vacío no se copia" dice "vacío" "$(copias crear)"

node 'cd /workspace; echo uno > a.txt; mkdir -p src node_modules; echo x > node_modules/x; echo secreto > src/privado; chmod 600 src/privado; ln a.txt duro.txt'
comprobar "crea la primera copia" dice "copia creada" "$(copias crear)"
comprobar "sin cambios no hace otra" dice "sin cambios" "$(copias crear)"
buena="$(primera)"
comprobar "el agente no puede leer las copias" bash -c '! setpriv --reuid=node --regid=node --init-groups -- ls /copias 2>/dev/null'

sleep 1.1
node 'cd /workspace; echo dos > a.txt; rm -r src; echo nuevo > b.txt'
comprobar "restaura" dice "proyecto restaurado" "$(copias restaurar "$buena")"
comprobar "vuelve el contenido" test "$(cat /workspace/a.txt)" = uno
comprobar "vuelve lo borrado, con sus permisos" test "$(stat -c %a /workspace/src/privado)" = 600
comprobar "se va lo que no estaba" test ! -e /workspace/b.txt
comprobar "las dependencias se quedan" test -e /workspace/node_modules/x
comprobar "guarda antes el estado que había" dice "antes-de-restaurar" "$(copias listar)"

sleep 1.1
head -c 40 "/copias/$buena.tar.gz" > /copias/2020-01-01_000000_sesion.tar.gz
comprobar "una copia dañada no cambia nada" dice "no se ha cambiado nada" "$(copias restaurar 2020-01-01_000000_sesion || true)"
comprobar "el proyecto sigue igual" test "$(cat /workspace/a.txt)" = uno
comprobar "rechaza un nombre que es una ruta" dice "no válido" "$(copias restaurar ../../etc/passwd || true)"

# Un tar que falla al extraer hace de disco lleno.
mkdir /tmp/tar-roto
cat > /tmp/tar-roto/tar <<'EOF'
#!/bin/sh
case " $* " in *" -xpzf "*) echo "No queda espacio" >&2; exit 2 ;; esac
exec /usr/bin/tar "$@"
EOF
chmod 755 /tmp/tar-roto /tmp/tar-roto/tar
salida="$(PATH="/tmp/tar-roto:$PATH" bash "$guion" restaurar "$buena" 2>/dev/null || true)"
rm -r /tmp/tar-roto
comprobar "avisa si la restauración no termina" dice "no ha terminado" "$salida"
comprobar "y no deja el temporal ocupando espacio" test ! -e /copias/.restaurar

node 'echo tres > /workspace/c.txt'
sleep 1.1
COPIAS_MAX=2 bash "$guion" crear manual >/dev/null
comprobar "solo conserva las últimas" test "$(copias listar | wc -l)" = 2

exit "$fallos"
