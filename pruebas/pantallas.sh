#!/usr/bin/env bash
# Las pantallas de iniciar.sh caben en una ventana de 80 o 120 columnas y 30 líneas, con
# todo activado y nombres de 30 letras. No necesita Docker: sus respuestas son de mentira.
# Las funciones de abajo sustituyen a las de iniciar.sh, que las llama.
# shellcheck disable=SC2034,SC2329
set -uo pipefail

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
raiz=$(dirname "$(dirname "$(readlink -f "$0")")")
sed '/^# ─── Arranque/,$d; /^cd "\$(dirname/d' "$raiz/iniciar.sh" >"$T/funciones.sh"
cd "$T" || exit 1
# shellcheck source=/dev/null
source ./funciones.sh

LARGO=un-proyecto-con-treinta-letras
USOS=claude,local,chat,vscode RED=normal
version_nueva() { echo 99; }
proyectos() { printf '%s\n' web "$LARGO"; }
encendido() { true; }
puerto_actual() { echo 3001; }
desplazamiento() { echo 1; }
encender() { true; }
leer() { printf '   %s ' "$1" >&2; echo "$RESPUESTA"; }
copias() { for i in {10..24}; do echo "2026-01-${i}_101500_antes-de-restaurar|1,2 MB"; done; }
dk() { echo 'qwen3.6-35b-a3b|sin configurar|'; }
requisitos_de_prueba() {
  local n
  for n in "Docker" "Docker en marcha" "Entorno aislado" "Conexión con Anthropic" "Ollama instalado" "Open WebUI" "VS Code"; do
    req "$n" ok "Instalado"
  done
  req "Cuenta de Claude" info "Pro, Max o Team. Se inicia sesión en cada proyecto la primera vez"
  req "Tarjeta gráfica NVIDIA" aviso "No se encuentra: el modelo irá en el procesador, mucho más lento"
  req "Un modelo descargado" falta "Ollama no tiene ningún modelo" "Descargar un modelo" accion
  dibujar_requisitos 0
}

fallos=0
probar() {
  local nombre=$1 columnas pantalla ancho alto estado
  shift
  for columnas in 80 120; do
    pantalla=$(COLUMNS=$columnas "$@" 2>&1 | sed 's/.*\r//; s/\x1b[[(][0-9;?]*[A-Za-z]//g')
    ancho=$(wc -L <<<"$pantalla")
    alto=$(wc -l <<<"$pantalla")
    estado="ok "
    if [ "$ancho" -ge "$columnas" ] || [ "$alto" -gt 30 ] || [[ $pantalla == *"${LARGO}encendido"* ]]; then
      estado=MAL
      fallos=1
      echo "$pantalla"
    fi
    echo "$estado $nombre a $columnas columnas: ocupa $ancho x $alto"
  done
}

RESPUESTA=0
probar "proyectos" menu_proyectos
probar "proyecto" menu_proyecto "$LARGO"
probar "copias" menu_copias "$LARGO"
probar "internet" menu_red "$LARGO"
probar "archivos" menu_archivos "$LARGO"
probar "requisitos" requisitos_de_prueba
RESPUESTA=""
probar "qué usar" elegir_usos
exit "$fallos"
