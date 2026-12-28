#!/usr/bin/env bash
# Lanzador de bulkhead para Linux: el equivalente de iniciar.cmd en Windows.
# Pregunta qué vas a usar, comprueba los requisitos hasta que están en verde y gestiona
# los proyectos: cada uno en su contenedor, con su cortafuegos y sus copias.
#
#   ./iniciar.sh                 menú
#   ./iniciar.sh --elegir        vuelve a preguntar qué vas a usar
#   ./iniciar.sh --llamacpp      modelo local con llama.cpp dentro de Docker
#   ./iniciar.sh --comprobar     solo la lista de requisitos (0 si todo está listo)
#   ./iniciar.sh --validar-carpeta RUTA   ¿se puede compartir esa carpeta?
set -uo pipefail
# Las acciones de los requisitos (accion_*) se llaman por su nombre desde ACCIONES.
# shellcheck disable=SC2317,SC2329

cd "$(dirname "$(readlink -f "$0")")" || exit 1
DIR="$PWD"
ENVF="$DIR/.env"
# Proyectos con carpeta compartida: "<nombre>.carpeta" con la ruta y el modo. Está fuera
# de cualquier carpeta compartida: un agente no puede cambiarla.
DIR_PROYECTOS="$DIR/proyectos"
# Debe coincidir con LABEL bulkhead.version del Dockerfile.
VERSION_IMAGEN=9
PREFIJO=bulkhead
NOMBRE_VALIDO='^[a-z][a-z0-9-]{0,29}$'
IMAGEN_OPENWEBUI=ghcr.io/open-webui/open-webui:v0.12.4

if [ -t 1 ]; then
  VERDE=$'\e[32m' ROJO=$'\e[31m' AMARILLO=$'\e[33m' CIAN=$'\e[36m' NEGRITA=$'\e[1m' NORMAL=$'\e[0m'
  F_OK=$'\e[30;42m' F_NO=$'\e[97;41m' F_AV=$'\e[30;43m' F_IN=$'\e[97;46m' F_ES=$'\e[97;100m' F_NUM=$'\e[97;46m'
else
  VERDE='' ROJO='' AMARILLO='' CIAN='' NEGRITA='' NORMAL='' F_OK='' F_NO='' F_AV='' F_IN='' F_ES='' F_NUM=''
fi

# Escribe un texto con el cursor ya en la columna $1. Si no cabe, sigue debajo, en la misma
# columna y sin partir palabras. La sangría del texto se conserva.
escribir() {
  local sangria=${2%%[! ]*} margen n resto
  printf -v margen '%*s%s' "$1" '' "$sangria"
  n=$((${COLUMNS:-80} - ${#margen} - 1))
  if [ "$n" -lt 20 ]; then n=20; fi
  resto=${2#"$sangria"}
  printf '%s%s' "${3:-}" "$sangria"
  while [[ $resto =~ ^(.{1,$n})(\ +|$) || $resto =~ ^([^\ ]+)\ * ]]; do
    printf '%s' "${BASH_REMATCH[1]}"
    resto=${resto:${#BASH_REMATCH[0]}}
    if [ -n "$resto" ]; then printf '\n%s' "$margen"; fi
  done
  printf '%s\n' "$NORMAL"
}

ok()      { printf '   %s OK %s' "$F_OK" "$NORMAL"; escribir 7 "  $*"; }
aviso()   { printf '   %s !! %s' "$F_AV" "$NORMAL"; escribir 7 "  $*" "$AMARILLO"; }
fallo()   { printf '   %s NO %s' "$F_NO" "$NORMAL"; escribir 7 "  $*" "$ROJO"; }
nota()    { escribir 0 "         $*"; }
grupo()   { printf '   %s%s%s\n' "$CIAN" "$*" "$NORMAL"; }
seccion() { echo; grupo "$@"; }
# printf cuenta bytes, no letras: con tildes descuadraría las columnas.
if [ "$(locale charmap 2>/dev/null)" != UTF-8 ]; then export LC_ALL=C.UTF-8; fi
ancho()   { printf '%s%*s' "$1" $((${#1} < $2 ? $2 - ${#1} : 1)) ''; }
opcion()  { printf '     %s%-2s%s %s%s%s' "$CIAN" "$1" "$NORMAL" "$NEGRITA" "$(ancho "$2" 24)" "$NORMAL"; escribir 32 "${3:-}"; }
dato()    { printf '   %-16s' "$1"; escribir 19 "$2" "${3:-}"; }

banner() {
  clear 2>/dev/null || true
  printf '\n  %s┌──────────────────────────────────────────────────────────┐%s\n' "$CIAN" "$NORMAL"
  printf '  %s│%s   %sbulkhead%s                                               %s│%s\n' "$CIAN" "$NORMAL" "$NEGRITA" "$NORMAL" "$CIAN" "$NORMAL"
  printf '  %s│%s   Agentes de IA en un entorno aislado para cada uno de   %s│%s\n' "$CIAN" "$NORMAL" "$CIAN" "$NORMAL"
  printf '  %s│%s   tus proyectos, protegido por un cortafuegos.           %s│%s\n' "$CIAN" "$NORMAL" "$CIAN" "$NORMAL"
  printf '  %s└──────────────────────────────────────────────────────────┘%s\n' "$CIAN" "$NORMAL"
}

# Lee una línea. El texto va a la salida de error para poder usarlo en $(...). Si se cierra
# la entrada (Ctrl+D) hay que salir del programa, no solo de $(...): si no, el menú se
# repetiría sin fin.
trap 'exit 0' TERM
leer() {
  local r
  IFS= read -rp "   $1 " r || { echo >&2; kill -TERM $$; exit 0; }
  printf '%s' "$r"
}

pausa() { leer "${1:-Pulsa Enter para continuar}" >/dev/null; }

esperar_tecla() {
  echo
  aviso "$1"
  shift
  local l
  for l in "$@"; do nota "$l"; done
  echo
  pausa
}

dk() { docker "$@" </dev/null 2>/dev/null; }

# docker con un indicador de progreso. Con -s no informa de los fallos.
esperar() {
  local silencioso=0
  if [ "$1" = -s ]; then silencioso=1; shift; fi
  local texto=$1 log pid st i=0 ini=$SECONDS giro='-\|/'
  shift
  log=$(mktemp)
  docker "$@" </dev/null >"$log" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r   %s%s    %s  %ds%s ' "$CIAN" "${giro:$((i % 4)):1}" "$texto" $((SECONDS - ini)) "$NORMAL"
    i=$((i + 1))
    sleep 0.2
  done
  wait "$pid"
  st=$?
  printf '\r%78s\r' ''
  if [ "$st" -ne 0 ]; then
    if [ "$silencioso" = 0 ]; then
      fallo "$texto"
      nota "Últimas líneas del registro:"
      tail -n 25 "$log" | while IFS= read -r l; do nota "  $l"; done
    fi
    rm -f "$log"
    return 1
  fi
  ok "$texto  ($((SECONDS - ini)) s)"
  rm -f "$log"
}

abrir_url() { xdg-open "$1" >/dev/null 2>&1 & }

# ─── .env ─────────────────────────────────────────────────────────────────────

leer_env() {
  [ -f "$ENVF" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=\(.*\)$/\1/p" "$ENVF" | tail -n 1 | sed 's/[[:space:]]*$//'
}

fijar_env() {
  local k=$1 v=$2 tmp
  touch "$ENVF"
  if grep -q "^[[:space:]]*${k}[[:space:]]*=" "$ENVF"; then
    tmp=$(mktemp)
    K="$k" V="$v" awk '{ if ($0 ~ "^[[:space:]]*" ENVIRON["K"] "[[:space:]]*=") print ENVIRON["K"] "=" ENVIRON["V"]; else print }' "$ENVF" >"$tmp"
    cat "$tmp" >"$ENVF"
    rm -f "$tmp"
  else
    if [ -s "$ENVF" ] && [ -n "$(tail -c 1 "$ENVF")" ]; then echo >>"$ENVF"; fi
    echo "$k=$v" >>"$ENVF"
  fi
}

# ─── Qué vas a usar ───────────────────────────────────────────────────────────
# Se guarda en .env (USOS, SERVIDOR_LOCAL, FIREWALL_RED). Con solo Claude, los proyectos
# no pueden conectarse a nada del equipo (LOCAL_URL=off).

CLAVES=(claude local chat vscode)
declare -A TITULO=([claude]="Claude Code" [local]="IA local (agente)" [chat]="Chat en el navegador" [vscode]="VS Code")
declare -A DESC=(
  [claude]="El agente de Anthropic, con tu cuenta de Claude (Pro, Max o Team)"
  [local]="OpenCode con un modelo que corre en tu equipo. Gratis; mejor con NVIDIA"
  [chat]="Open WebUI con tu modelo local. No ve tus proyectos"
  [vscode]="Abrir los proyectos en el editor")
SERVIDORES=(llamacpp ollama lmstudio)
declare -A NOMBRE_SERVIDOR=([llamacpp]="llama.cpp dentro de Docker (recomendado en Linux)" [ollama]="Ollama" [lmstudio]="LM Studio")
declare -A PUERTO_SERVIDOR=([ollama]=11434 [lmstudio]=1234)

USOS="" SERVIDOR=llamacpp RED=estricta URL_LOCAL=off LLAMACPP=0 FORZADO="" MENSAJE=""
PROFILES=()

usa() { [[ ",$USOS," == *",$1,"* ]]; }
usa_modelo() { usa local || usa chat; }
red_estricta() { [ "$RED" = estricta ]; }

cargar_usos() {
  local u lista=() partes=()
  IFS=',' read -ra partes <<<"$(leer_env USOS)"
  for u in "${partes[@]}"; do
    u=$(tr -d '[:space:]' <<<"$u" | tr '[:upper:]' '[:lower:]')
    if [ -n "${TITULO[$u]:-}" ]; then lista+=("$u"); fi
  done
  USOS=$(IFS=,; echo "${lista[*]}")
  SERVIDOR=$(leer_env SERVIDOR_LOCAL | tr '[:upper:]' '[:lower:]')
  if [ -n "$FORZADO" ]; then SERVIDOR=$FORZADO; fi
  if [ -z "${NOMBRE_SERVIDOR[$SERVIDOR]:-}" ]; then SERVIDOR=llamacpp; fi
  if [ "$(leer_env FIREWALL_RED | tr '[:upper:]' '[:lower:]')" = normal ]; then RED=normal; else RED=estricta; fi
}

# LOCAL_URL según lo elegido. Un valor propio en .env (otro servidor) se respeta.
aplicar_usos() {
  local actual url
  LLAMACPP=0
  PROFILES=()
  if usa_modelo && [ "$SERVIDOR" = llamacpp ]; then LLAMACPP=1; PROFILES=(--profile llamacpp); fi
  actual=$(leer_env LOCAL_URL)
  if ! usa_modelo; then
    url=off
  else
    case "$actual" in
      "" | off | http://host.docker.internal:1234 | http://host.docker.internal:11434 | http://llamacpp:8080 | http://llamacpp:8090)
        case "$SERVIDOR" in
          ollama) url=http://host.docker.internal:11434 ;;
          lmstudio) url=http://host.docker.internal:1234 ;;
          *) url=http://llamacpp:8090 ;;
        esac ;;
      *) url=$actual ;;
    esac
  fi
  fijar_env LOCAL_URL "$url"
  URL_LOCAL=$url
  fijar_env FIREWALL_RED "$RED"
  if usa vscode; then fijar_env FIREWALL_VSCODE 1; else fijar_env FIREWALL_VSCODE 0; fi
}

guardar_usos() {
  fijar_env USOS "$USOS"
  fijar_env SERVIDOR_LOCAL "$SERVIDOR"
  aplicar_usos
}

elegir_usos() {
  local sel=$USOS serv=$SERVIDOR red=$RED op i k marca con_modelo
  if [ -z "$sel" ]; then sel=claude; fi
  while true; do
    banner
    seccion "¿QUÉ VAS A USAR?"
    nota "Marca solo lo que necesites: cuanto menos actives, menos hay que instalar"
    nota "y menos puertas tiene el entorno. Puedes cambiarlo cuando quieras."
    echo
    for i in "${!CLAVES[@]}"; do
      k=${CLAVES[$i]}
      if [[ ",$sel," == *",$k,"* ]]; then marca="${VERDE}[x]${NORMAL}"; else marca="[ ]"; fi
      printf '     %s%s%s  %s %s' "$CIAN" $((i + 1)) "$NORMAL" "$marca" "$(ancho "${TITULO[$k]}" 22)"
      escribir 34 "${DESC[$k]}"
    done
    con_modelo=0
    if [[ ",$sel," == *,local,* || ",$sel," == *,chat,* ]]; then con_modelo=1; fi
    if [ "$con_modelo" = 1 ]; then
      echo
      opcion S "Servidor del modelo" "${NOMBRE_SERVIDOR[$serv]}   (S para cambiar)"
    fi
    echo
    if [ "$red" = estricta ]; then
      opcion R "Salida a internet" "Estricta   (R para cambiar)"
      opcion "" "" "Solo Anthropic. Sin GitHub, npm ni PyPI: tus datos solo pueden ir a Claude"
    else
      opcion R "Salida a internet" "Normal   (R para cambiar)"
      opcion "" "" "Anthropic, GitHub, npm y PyPI: para programar con repositorios y dependencias"
    fi
    echo
    if [[ ",$sel," == *,claude,* ]] && [ "$con_modelo" = 0 ]; then
      ok "Solo Claude: los agentes no pueden conectarse a nada de tu equipo"
    elif [ "$con_modelo" = 1 ] && [ "$serv" != llamacpp ]; then
      nota "Con $serv, los proyectos pueden conectarse a ese único puerto de tu equipo."
    fi
    echo
    op=$(leer "Número para marcar o desmarcar, Enter para continuar:")
    op=${op// /}; op=${op^^}
    case "$op" in
      "")
        if [[ ",$sel," != *,claude,* ]] && [ "$con_modelo" = 0 ]; then
          esperar_tecla "Elige al menos una IA" "Claude Code, IA local o chat en el navegador."
          continue
        fi
        USOS=""
        for k in "${CLAVES[@]}"; do
          if [[ ",$sel," == *",$k,"* ]]; then USOS="${USOS:+$USOS,}$k"; fi
        done
        SERVIDOR=$serv
        RED=$red
        guardar_usos
        return ;;
      R) if [ "$red" = estricta ]; then red=normal; else red=estricta; fi ;;
      S)
        if [ "$con_modelo" = 1 ]; then
          for i in "${!SERVIDORES[@]}"; do
            if [ "${SERVIDORES[$i]}" = "$serv" ]; then serv=${SERVIDORES[$(((i + 1) % ${#SERVIDORES[@]}))]}; break; fi
          done
        fi ;;
      [1-4])
        k=${CLAVES[$((op - 1))]}
        if [[ ",$sel," == *",$k,"* ]]; then
          sel=$(tr ',' '\n' <<<"$sel" | grep -vx "$k" | paste -sd, -)
        else
          sel="${sel:+$sel,}$k"
        fi ;;
      *) esperar_tecla "Opción no válida: '$op'" "Escribe un número de la lista, o Enter para continuar." ;;
    esac
  done
}

# ─── Imagen ───────────────────────────────────────────────────────────────────

imagen() {
  local i
  i=$(dk compose config --images | grep -v llama | head -n 1)
  echo "${i:-ghcr.io/abarriuso/bulkhead:$VERSION_IMAGEN}"
}

version_de() { dk image inspect --format '{{index .Config.Labels "bulkhead.version"}}' "$1"; }

# Descarga la imagen publicada; si no se puede (o es de otra versión), la construye aquí.
preparar_imagen() {
  local actualizar=${1:-} img
  img=$(imagen)
  if [ -z "$actualizar" ] && [ "$(version_de "$img")" = "$VERSION_IMAGEN" ]; then ok "Imagen del entorno lista"; return 0; fi
  nota "Descarga Claude Code, OpenCode y las herramientas (cerca de 1 GB la primera vez)."
  local descargada=1
  esperar -s "Descargando el entorno" compose pull workspace || descargada=0
  if { [ "$descargada" = 1 ] || [ -z "$actualizar" ]; } && [ "$(version_de "$img")" = "$VERSION_IMAGEN" ]; then
    ok "Imagen del entorno lista"
    return 0
  fi
  nota "No hay una versión publicada compatible: se construye en este equipo (5-10 minutos)."
  if [ -n "$actualizar" ]; then
    esperar "Construyendo el entorno" compose build --pull --no-cache workspace
  else
    esperar "Construyendo el entorno" compose build --pull workspace
  fi
}

# ─── Requisitos ───────────────────────────────────────────────────────────────
# Cada requisito: ok (verde), falta (rojo), espera (depende de otro), aviso (recomendado)
# o info. Los que tienen arreglo llevan una acción, que se lanza con su número.

REQ_NOMBRE=() REQ_ESTADO=() REQ_DETALLE=() REQ_ACCION_TXT=() REQ_ACCION=() REQ_OPC=()

req() {
  REQ_NOMBRE+=("$1"); REQ_ESTADO+=("$2"); REQ_DETALLE+=("$3")
  REQ_ACCION_TXT+=("${4:-}"); REQ_ACCION+=("${5:-}"); REQ_OPC+=("${6:-0}")
}

# Pregunta antes de ejecutar una orden con sudo: el usuario la ve entera.
con_sudo() {
  echo
  nota "Se va a ejecutar (pide tu contraseña):"
  nota "  sudo $*"
  local r
  r=$(leer "¿Seguir? (s/N)")
  if [[ $r == [sS]* ]]; then sudo "$@" || MENSAJE="La orden ha fallado: sudo $*"; fi
}

estado_docker() {
  local salida
  if ! command -v docker >/dev/null; then echo sin-instalar; return; fi
  if salida=$(docker info --format '{{.OSType}}' </dev/null 2>&1); then
    if dk compose version >/dev/null; then echo ok; else echo sin-compose; fi
  elif grep -qi 'permission denied' <<<"$salida"; then echo sin-permiso
  else echo parado; fi
}

accion_instalar_docker() {
  abrir_url https://docs.docker.com/engine/install/
  MENSAJE="Instala Docker Engine para tu distribución (se ha abierto la guía) o Docker Desktop para Linux, que añade una máquina virtual entre los agentes y tu sistema."
}

accion_permiso_docker() {
  con_sudo usermod -aG docker "$USER"
  MENSAJE="Cierra la sesión y vuelve a entrar para que el permiso tenga efecto. Ojo: el grupo docker equivale a ser administrador; no lo des a usuarios en los que no confíes."
}

accion_arrancar_docker() {
  if systemctl --user cat docker-desktop >/dev/null 2>&1; then
    systemctl --user start docker-desktop && MENSAJE="Arrancando Docker Desktop..."
  else
    con_sudo systemctl start docker
  fi
}

accion_compose() {
  abrir_url https://docs.docker.com/compose/install/linux/
  MENSAJE="Instala el complemento 'docker compose' (paquete docker-compose-plugin). Se ha abierto la guía."
}

accion_imagen() {
  if ! preparar_imagen; then
    nota "Causas habituales: sin conexión a internet o poco espacio en disco."
    pausa
  fi
}

llega_anthropic() { curl -s --max-time 5 -o /dev/null https://api.anthropic.com </dev/null; }

# Servidor del modelo visto desde el equipo: imprime los modelos; falla si no responde.
modelos_equipo() {
  local url=${URL_LOCAL/host.docker.internal/localhost} r
  r=$(curl -sf --max-time 2 "$url/v1/models" </dev/null) || return 1
  if command -v jq >/dev/null; then
    jq -r '.data[].id' <<<"$r" | grep -viE embed || true
  else
    grep -o '"id" *: *"[^"]*"' <<<"$r" | sed 's/.*"\([^"]*\)"$/\1/' | grep -viE embed || true
  fi
}

# En Linux el modelo del equipo tiene que escuchar fuera de 127.0.0.1 para que los
# contenedores lleguen (por la pasarela de Docker).
escucha_para_docker() {
  command -v ss >/dev/null || return 0
  grep -qvE '^(127\.[0-9.]+|\[::1\]):' < <(ss -ltnH "sport = :$1" 2>/dev/null | awk '{print $4}')
}

accion_ollama_instalar() {
  abrir_url https://ollama.com/download/linux
  MENSAJE="Instala Ollama con las instrucciones de la página que se ha abierto."
}
accion_ollama_arrancar() {
  if systemctl cat ollama >/dev/null 2>&1; then con_sudo systemctl start ollama
  else nohup ollama serve >/dev/null 2>&1 & MENSAJE="Arrancando Ollama..."; fi
}
accion_ollama_modelo() {
  local m
  m=$(leer "Modelo a descargar (Enter = qwen3:8b; más en https://ollama.com/library):")
  m=${m// /}
  ollama pull "${m:-qwen3:8b}" || MENSAJE="No se pudo descargar ${m:-qwen3:8b}."
}
accion_lmstudio_instalar() {
  abrir_url https://lmstudio.ai/download
  MENSAJE="Descarga LM Studio para Linux (AppImage) de la página que se ha abierto."
}
accion_lmstudio_arrancar() {
  local lms
  lms=$(command -v lms || echo "$HOME/.lmstudio/bin/lms")
  if [ -x "$lms" ]; then "$lms" server start >/dev/null 2>&1 & MENSAJE="Arrancando el servidor de LM Studio..."
  else MENSAJE="En LM Studio: pestaña Developer -> Start Server."; fi
}
accion_lmstudio_modelo() { MENSAJE="En LM Studio: pestaña Discover, busca 'Qwen3.5 9B' y descárgalo."; }
accion_escuchar() {
  if [ "$SERVIDOR" = ollama ]; then
    MENSAJE="Ollama solo escucha en 127.0.0.1. Con 'sudo systemctl edit ollama' añade [Service] Environment=OLLAMA_HOST=0.0.0.0 y reinícialo. Queda visible en tu red: ciérralo con el cortafuegos del sistema (ufw) o usa llama.cpp en Docker."
  else
    MENSAJE="LM Studio solo escucha en 127.0.0.1. En Developer -> Settings activa 'Serve on Local Network'. Queda visible en tu red: ciérralo con el cortafuegos del sistema (ufw) o usa llama.cpp en Docker."
  fi
}
accion_nvidia() {
  abrir_url https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html
  MENSAJE="Instala el controlador de NVIDIA y NVIDIA Container Toolkit (se ha abierto la guía), y reinicia Docker."
}
accion_llamacpp() {
  if ! esperar "Arrancando llama.cpp" compose --profile llamacpp up -d llamacpp; then
    nota "Comprueba que Docker ve la tarjeta gráfica: docker run --rm --gpus all ubuntu nvidia-smi"
    pausa
  fi
}
accion_llamacpp_recrear() { esperar "Arrancando llama.cpp" compose --profile llamacpp up -d --force-recreate llamacpp; }
accion_openwebui() { esperar "Descargando Open WebUI" compose --profile openwebui pull openwebui; }
accion_vscode() {
  abrir_url https://code.visualstudio.com/download
  MENSAJE="Instala VS Code (.deb o .rpm) desde la página que se ha abierto."
}

requisitos_modelo() {
  local d=$1 salud modelos puerto
  if [ "$SERVIDOR" = llamacpp ]; then
    if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then
      req "Tarjeta gráfica NVIDIA" ok "$(nvidia-smi -L 2>/dev/null | head -n 1 | cut -d'(' -f1)"
    else
      req "Tarjeta gráfica NVIDIA" falta "No se encuentra (nvidia-smi). Sin ella, elige Ollama o LM Studio (E)" "Guía del controlador y del toolkit" accion_nvidia
    fi
    if [ "$d" != ok ]; then req "llama.cpp con el modelo" espera "Cuando Docker esté en marcha"; return; fi
    if ! grep -q nvidia < <(dk info --format '{{json .Runtimes}}') && [ ! -e /etc/cdi/nvidia.yaml ] && [ ! -e /var/run/cdi/nvidia.yaml ]; then
      req "NVIDIA Container Toolkit" falta "Docker no puede usar la tarjeta gráfica" "Guía de instalación" accion_nvidia
      req "llama.cpp con el modelo" espera "Cuando Docker vea la tarjeta gráfica"
      return
    fi
    req "NVIDIA Container Toolkit" ok "Docker puede usar la tarjeta gráfica"
    salud=$(dk inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$PREFIJO-llamacpp-1")
    case "$salud" in
      healthy)  req "llama.cpp con el modelo" ok "En marcha" ;;
      starting) req "llama.cpp con el modelo" espera "Arrancando; la primera vez descarga el modelo (varios GB)" ;;
      "")       req "llama.cpp con el modelo" falta "No está arrancado" "Arrancar llama.cpp (la primera vez descarga el modelo)" accion_llamacpp ;;
      *)        req "llama.cpp con el modelo" falta "Estado: $salud. Mira: docker compose logs llamacpp" "Volver a arrancarlo" accion_llamacpp_recrear ;;
    esac
    return
  fi

  if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then req "Tarjeta gráfica NVIDIA" ok "$(nvidia-smi -L 2>/dev/null | head -n 1 | cut -d'(' -f1)" "" "" 1
  else req "Tarjeta gráfica NVIDIA" aviso "No se encuentra: el modelo irá en el procesador, mucho más lento" "" "" 1; fi

  case "$URL_LOCAL" in
    http://host.docker.internal:1234 | http://host.docker.internal:11434) ;;
    *)
      if modelos_equipo >/dev/null; then req "Servidor del modelo" ok "Responde en $URL_LOCAL (definido en .env)"
      else req "Servidor del modelo" falta "No responde en $URL_LOCAL (definido en .env)"; fi
      return ;;
  esac

  puerto=${PUERTO_SERVIDOR[$SERVIDOR]}
  if [ "$SERVIDOR" = ollama ]; then
    if ! command -v ollama >/dev/null; then
      req "Ollama instalado" falta "No está instalado" "Instalar Ollama" accion_ollama_instalar
      req "Ollama en marcha" espera "Primero hay que instalarlo"
      req "Un modelo descargado" espera "Primero hay que instalarlo"
      return
    fi
    req "Ollama instalado" ok "Instalado"
  else
    if ! command -v lms >/dev/null && [ ! -d "$HOME/.lmstudio" ]; then
      req "LM Studio instalado" falta "No está instalado" "Descargar LM Studio" accion_lmstudio_instalar
      req "Servidor de LM Studio" espera "Primero hay que instalarlo"
      req "Un modelo descargado" espera "Primero hay que instalarlo"
      return
    fi
    req "LM Studio instalado" ok "Instalado"
  fi
  if ! modelos=$(modelos_equipo); then
    if [ "$SERVIDOR" = ollama ]; then req "Ollama en marcha" falta "No responde en el puerto $puerto" "Arrancar Ollama" accion_ollama_arrancar
    else req "Servidor de LM Studio" falta "No responde en el puerto $puerto" "Arrancar el servidor" accion_lmstudio_arrancar; fi
    req "Un modelo descargado" espera "Cuando el servidor esté en marcha"
    return
  fi
  req "Servidor del modelo" ok "Responde en el puerto $puerto"
  if escucha_para_docker "$puerto"; then req "Accesible desde Docker" ok "Escucha fuera de 127.0.0.1"
  else req "Accesible desde Docker" falta "Solo escucha en 127.0.0.1: los proyectos no llegan" "Cómo arreglarlo" accion_escuchar; fi
  if [ -n "$modelos" ]; then req "Un modelo descargado" ok "$(head -n 3 <<<"$modelos" | paste -sd, - | sed 's/,/, /g')"
  elif [ "$SERVIDOR" = ollama ]; then req "Un modelo descargado" falta "Ollama no tiene ningún modelo" "Descargar un modelo" accion_ollama_modelo
  else req "Un modelo descargado" falta "LM Studio no tiene ningún modelo" "Cómo descargar uno" accion_lmstudio_modelo; fi
}

requisitos() {
  REQ_NOMBRE=() REQ_ESTADO=() REQ_DETALLE=() REQ_ACCION_TXT=() REQ_ACCION=() REQ_OPC=()
  local d
  d=$(estado_docker)
  case "$d" in
    sin-instalar)
      req "Docker" falta "No está instalado" "Guía de instalación" accion_instalar_docker
      req "Docker en marcha" espera "Primero hay que instalarlo" ;;
    sin-permiso)
      req "Docker" ok "Instalado"
      req "Permiso para usar Docker" falta "Tu usuario no puede usar Docker" "Añadirte al grupo docker (pide contraseña)" accion_permiso_docker ;;
    parado)
      req "Docker" ok "Instalado"
      req "Docker en marcha" falta "El servicio de Docker no responde" "Arrancar Docker" accion_arrancar_docker ;;
    sin-compose)
      req "Docker" ok "Instalado y en marcha"
      req "Docker Compose" falta "No se encuentra 'docker compose'" "Guía de instalación" accion_compose ;;
    *)
      req "Docker" ok "Instalado y en marcha"
      req "Docker Compose" ok "Disponible" ;;
  esac
  if [ "$d" != ok ]; then req "Entorno aislado" espera "Cuando Docker esté en marcha"
  elif [ "$(version_de "$(imagen)")" = "$VERSION_IMAGEN" ]; then req "Entorno aislado" ok "Listo (versión $VERSION_IMAGEN)"
  else req "Entorno aislado" falta "Hay que descargarlo (cerca de 1 GB)" "Descargar el entorno" accion_imagen; fi

  if usa claude; then
    if llega_anthropic; then req "Conexión con Anthropic" ok "Se llega a api.anthropic.com"
    else req "Conexión con Anthropic" falta "No se llega a api.anthropic.com: revisa la conexión a internet"; fi
    req "Cuenta de Claude" info "Pro, Max o Team. Se inicia sesión en cada proyecto la primera vez"
  fi
  if usa_modelo; then requisitos_modelo "$d"; fi
  if usa chat; then
    if [ "$d" != ok ]; then req "Open WebUI" espera "Cuando Docker esté en marcha"
    elif dk image inspect --format '{{.Id}}' "$IMAGEN_OPENWEBUI" >/dev/null; then req "Open WebUI" ok "Descargado"
    else req "Open WebUI" falta "Hay que descargarlo (varios GB)" "Descargar Open WebUI" accion_openwebui; fi
  fi
  if usa vscode; then
    if command -v code >/dev/null; then req "VS Code" ok "Instalado"
    else req "VS Code" falta "No está instalado" "Descargar VS Code" accion_vscode; fi
  fi
}

ACCIONES=()
dibujar_requisitos() {
  local listo=$1 i n=0 marca color u partes=() texto=""
  # Sin la cabecera grande, para que quepa en 30 líneas con varias cosas por arreglar.
  clear 2>/dev/null || true
  seccion "LO QUE VAS A USAR"
  IFS=',' read -ra partes <<<"$USOS"
  for u in "${partes[@]}"; do texto="${texto:+$texto  ·  }${TITULO[$u]}"; done
  if usa_modelo; then texto+="   (${NOMBRE_SERVIDOR[$SERVIDOR]})"; fi
  escribir 0 "     $texto"
  if red_estricta; then echo "     Internet: estricta, solo Anthropic"
  else echo "     Internet: normal, Anthropic, GitHub, npm y PyPI"; fi
  seccion "LO QUE NECESITAS"
  ACCIONES=()
  for i in "${!REQ_NOMBRE[@]}"; do
    case "${REQ_ESTADO[$i]}" in
      ok) marca="$F_OK OK $NORMAL" color='' ;;
      falta) marca="$F_NO NO $NORMAL" color=$NEGRITA ;;
      aviso) marca="$F_AV !! $NORMAL" color='' ;;
      info) marca="$F_IN i  $NORMAL" color='' ;;
      *) marca="$F_ES .. $NORMAL" color='' ;;
    esac
    printf '   %s  %s' "$marca" "$(ancho "${REQ_NOMBRE[$i]}" 28)"
    escribir 37 "${REQ_DETALLE[$i]}" "$color"
    if [ -n "${REQ_ACCION[$i]}" ] && [[ ${REQ_ESTADO[$i]} == falta || ${REQ_ESTADO[$i]} == aviso ]] && [ "$n" -lt 9 ]; then
      n=$((n + 1))
      ACCIONES+=("${REQ_ACCION[$i]}")
      printf '            %s %d %s  %s%s%s\n' "$F_NUM" "$n" "$NORMAL" "$CIAN" "${REQ_ACCION_TXT[$i]}" "$NORMAL"
    fi
  done
  echo
  if [ -n "$MENSAJE" ]; then aviso "$MENSAJE"; echo; fi
  if [ "$listo" = 1 ]; then
    printf '   %sTodo listo.%s  Pulsa Enter para continuar.\n' "$VERDE" "$NORMAL"
  else
    nota "La lista se comprueba sola cada pocos segundos hasta que todo esté en verde."
    if [ "$n" -gt 0 ]; then nota "Pulsa el número de una acción para arreglarlo."; fi
  fi
  echo
  opcion E "Elegir qué usar" "Cambia lo que vas a usar"
  opcion 0 "Salir"
}

pendientes() {
  local i n=0
  for i in "${!REQ_NOMBRE[@]}"; do
    if [[ ${REQ_ESTADO[$i]} == falta || ${REQ_ESTADO[$i]} == espera ]] && [ "${REQ_OPC[$i]}" = 0 ]; then n=$((n + 1)); fi
  done
  echo "$n"
}

# 0 cuando todo lo obligatorio está en verde, 1 si se sale. Si ya lo está al entrar y
# no se pide "siempre", no se muestra.
pantalla_requisitos() {
  local siempre=${1:-} firma="" nueva listo t primera=1
  MENSAJE=""
  while true; do
    requisitos
    listo=0
    if [ "$(pendientes)" = 0 ]; then listo=1; fi
    if [ "$listo" = 1 ] && [ -z "$siempre" ] && [ "$primera" = 1 ]; then return 0; fi
    primera=0
    nueva="$(printf '%s|' "${REQ_ESTADO[@]}" "${REQ_DETALLE[@]}")$MENSAJE"
    if [ "$nueva" != "$firma" ]; then dibujar_requisitos "$listo"; firma=$nueva; fi
    t=""
    if ! IFS= read -rsn1 -t 4 t; then
      if [ -n "$t" ] || [ ! -t 0 ]; then return 1; fi
      continue
    fi
    case "$t" in
      "") if [ "$listo" = 1 ]; then return 0; fi ;;
      0) return 1 ;;
      e | E) elegir_usos; MENSAJE=""; firma="" ;;
      [1-9])
        if [ "$t" -le "${#ACCIONES[@]}" ]; then
          echo
          MENSAJE=""
          "${ACCIONES[$((t - 1))]}"
          firma=""
        fi ;;
    esac
  done
}

# ─── Carpeta compartida ───────────────────────────────────────────────────────
# Opcional, por proyecto. El agente ve solo esa carpeta, nunca el resto del disco. Se
# rechazan las que darían al agente algo más que el proyecto. Se comprueba al crearla y
# en cada arranque.

carpeta_de() { if [ -f "$DIR_PROYECTOS/$1.carpeta" ]; then sed -n '1{s/\r$//;p}' "$DIR_PROYECTOS/$1.carpeta"; fi; }
modo_carpeta() {
  if [ -f "$DIR_PROYECTOS/$1.carpeta" ] && [ "$(sed -n '2{s/\r$//;p}' "$DIR_PROYECTOS/$1.carpeta")" = lectura ]; then echo lectura; else echo escritura; fi
}

# ¿$1 es $2 o está dentro de $2?
dentro() { [ -n "$1" ] && [ -n "$2" ] && { [ "$1" = "$2" ] || [[ $1 == "$2"/* ]]; }; }

# Imprime el motivo y devuelve 0 si la carpeta NO se puede compartir.
carpeta_peligrosa() {
  local ruta=$1 proyecto=${2:-} r repo casa s f o
  if [[ $ruta != /* ]]; then echo "tiene que ser una ruta completa, que empiece por /"; return 0; fi
  # Todo se comprueba sobre la ruta real, con los enlaces resueltos: es la que se monta.
  r=$(realpath -m -- "$ruta")
  if [ "$r" = / ]; then echo "es la raíz del sistema"; return 0; fi
  # Docker separa con «:» la carpeta del equipo de la del contenedor.
  if [[ $r == *:* || $r == *$'\n'* ]]; then echo "su nombre tiene un carácter que Docker no admite (:)"; return 0; fi
  # Discos enteros. En WSL, /mnt/c es el disco de Windows: para eso está iniciar.cmd.
  if [[ $r =~ ^/(mnt|media|run/media|home)(/[^/]+)?$ ]] || [[ $r =~ ^/(run/)?media/[^/]+/[^/]+$ ]] || mountpoint -q -- "$r" 2>/dev/null; then
    if [ "$r" != "$(realpath -m -- "$HOME")" ]; then echo "es un disco entero o la carpeta de otro usuario: elige una carpeta concreta"; return 0; fi
  fi
  if [[ $r =~ ^/mnt/[a-z]/ ]] && grep -qi microsoft /proc/version 2>/dev/null; then echo "es una carpeta de Windows: usa bulkhead desde Windows (iniciar.cmd)"; return 0; fi
  repo=$(realpath -m -- "$DIR")
  if dentro "$r" "$repo" || dentro "$repo" "$r"; then echo "es o contiene la carpeta de bulkhead: el agente podría cambiar el propio lanzador"; return 0; fi
  casa=$(realpath -m -- "$HOME")
  if dentro "$casa" "$r"; then echo "contiene tu carpeta personal entera"; return 0; fi
  # .ssh, .aws, .password-store...: las carpetas personales que empiezan por punto.
  if [[ $r == "$casa"/.* ]]; then echo "es una carpeta de configuración, donde los programas guardan claves"; return 0; fi
  if dentro "$r" "$(dirname "$casa")" && ! dentro "$r" "$casa"; then echo "es la carpeta personal de otro usuario"; return 0; fi
  for s in /bin /boot /dev /etc /lib /lib32 /lib64 /libx32 /opt /proc /root /run /sbin /snap /srv /sys /tmp /usr /var "$casa/snap"; do
    if dentro "$r" "$s" || dentro "$s" "$r"; then echo "es o contiene una carpeta del sistema o de configuración ($s)"; return 0; fi
  done
  for s in DESKTOP DOCUMENTS DOWNLOAD PICTURES MUSIC VIDEOS; do
    s=$(xdg-user-dir "$s" 2>/dev/null || true)
    if [ -n "$s" ] && [ "$s" != "$casa" ] && dentro "$(realpath -m -- "$s")" "$r"; then
      echo "contiene tu carpeta '$(basename "$s")' entera: crea una subcarpeta solo para este proyecto"
      return 0
    fi
  done
  for f in "$DIR_PROYECTOS"/*.carpeta; do
    [ -e "$f" ] || continue
    if [ "$(basename "$f" .carpeta)" = "$proyecto" ]; then continue; fi
    o=$(realpath -m -- "$(sed -n '1{s/\r$//;p}' "$f")")
    if dentro "$r" "$o" || dentro "$o" "$r"; then echo "ya la usa el proyecto $(basename "$f" .carpeta): cada proyecto necesita su propia carpeta"; return 0; fi
  done
  return 1
}

# Lo que el agente deja en la carpeta compartida se ejecuta solo si se usa git o VS Code
# del equipo sobre ella, fuera del entorno aislado.
riesgos_carpeta() {
  local c=$1 h
  h=$(find "$c/.git/hooks" -maxdepth 1 -type f ! -name '*.sample' -printf '%f ' 2>/dev/null)
  if [ -n "$h" ]; then echo "ganchos de git: $h(se ejecutan con el git del equipo)"; fi
  if [ -f "$c/.vscode/tasks.json" ]; then echo ".vscode/tasks.json (tareas que el VS Code del equipo puede ejecutar)"; fi
  h=$(find "$c" -maxdepth 1 -type f \( -perm -u+x -o -name '*.desktop' \) -printf '%f ' 2>/dev/null | head -c 120)
  if [ -n "$h" ]; then echo "ejecutables en la raíz: $h"; fi
}

elegir_carpeta() {
  local nombre=$1 modo=$2 sugerida="$HOME/bulkhead/$1" c motivo n r
  echo
  if [ "$modo" = lectura ]; then
    ok "Solo lectura: el agente no puede cambiar ni borrar nada de esa carpeta"
    nota "Dentro del proyecto la verá en /entrada. Lo que haga lo guarda en el proyecto,"
    nota "dentro de Docker; tus archivos quedan intactos."
    nota "Ojo: lo que lea sí lo puede enviar a Anthropic al trabajar con Claude. No"
    nota "compartas una carpeta con datos que no deban salir de tu equipo."
  else
    aviso "Una carpeta compartida aísla menos que guardarlo todo dentro de Docker"
    nota "El agente puede leer, cambiar y borrar todo lo que haya en ella, y lo que deje"
    nota "llega a tu equipo. Para que siga siendo seguro:"
    nota "  - Usa una carpeta nueva y vacía, solo para este proyecto."
    nota "  - No ejecutes lo que cree el agente sin revisarlo (scripts, binarios, .desktop)."
    nota "  - No uses el git ni el VS Code del equipo sobre ella: trabaja con la terminal"
    nota "    y el VS Code del proyecto. Los ganchos de git y las tareas de VS Code se"
    nota "    ejecutarían en tu equipo sin ninguna protección."
    if [ "$(id -u)" != 1000 ]; then
      aviso "Tu usuario no es el 1000, que es el del agente: puede que no pueda escribir en ella."
    fi
  fi
  echo
  c=$(leer "Carpeta (Enter = $sugerida):")
  c=${c:-$sugerida}
  c=${c/#\~/$HOME}
  if motivo=$(carpeta_peligrosa "$c" "$nombre"); then esperar_tecla "No se puede compartir esa carpeta" "Motivo: $motivo"; return 1; fi
  c=$(realpath -m -- "$c")
  if [ -e "$c" ] && [ ! -d "$c" ]; then esperar_tecla "Eso es un archivo, no una carpeta" "$c"; return 1; fi
  if [ -d "$c" ]; then
    n=$(find "$c" -mindepth 1 -maxdepth 1 | wc -l)
    if [ "$n" -gt 0 ] && [ "$modo" != lectura ]; then
      echo
      aviso "La carpeta ya tiene $n elemento(s): el agente podrá leerlos, cambiarlos y borrarlos"
      r=$(leer "¿Compartirla igualmente? (s/N)")
      [[ $r == [sS]* ]] || return 1
    fi
  else
    mkdir -p -- "$c" || { esperar_tecla "No se pudo crear la carpeta" "$c"; return 1; }
  fi
  echo
  if [ -n "$(ls -A -- "$c" 2>/dev/null)" ]; then revisar_secretos "$c" || return 1; fi
  mkdir -p "$DIR_PROYECTOS"
  printf '%s\n%s\n' "$c" "$modo" >"$DIR_PROYECTOS/$nombre.carpeta"
  if [ "$modo" = lectura ]; then ok "Carpeta compartida (solo lectura): $c"; else ok "Carpeta compartida (lectura y escritura): $c"; fi
}

# ─── Proyectos ────────────────────────────────────────────────────────────────

nombre_compose() { if [ "$1" = general ]; then echo "$PREFIJO"; else echo "$PREFIJO-$1"; fi; }
contenedor() { echo "$(nombre_compose "$1")-workspace-1"; }

proyectos() {
  local v n f
  {
    dk volume ls -q --filter label=com.docker.compose.volume=workspace | while IFS= read -r v; do
      if [[ $v =~ ^$PREFIJO(-([a-z][a-z0-9-]*))?_workspace$ ]]; then echo "${BASH_REMATCH[2]:-general}"; fi
    done
    for f in "$DIR_PROYECTOS"/*.carpeta; do
      [ -e "$f" ] || continue
      n=$(basename "$f" .carpeta)
      if [[ $n =~ $NOMBRE_VALIDO ]]; then echo "$n"; fi
    done
  } | sort -u
}

encendido() { [ "$(dk inspect -f '{{.State.Running}}' "$(contenedor "$1")")" = true ]; }
puerto_actual() { dk inspect -f '{{with index .HostConfig.PortBindings "3000/tcp"}}{{(index . 0).HostPort}}{{end}}' "$(contenedor "$1")"; }

# El proyecto n usa 3000+n, 5173+n y 8080+n; "general" usa los puertos originales.
desplazamiento() {
  local p=$1 actual otro usados=() n=1
  actual=$(puerto_actual "$p")
  if [ -n "$actual" ]; then echo $((actual - 3000)); return; fi
  if [ "$p" = general ]; then echo 0; return; fi
  while IFS= read -r otro; do
    actual=$(puerto_actual "$otro")
    if [ -n "$actual" ]; then usados+=($((actual - 3000))); fi
  done < <(proyectos)
  while [[ " ${usados[*]} " == *" $n "* ]]; do n=$((n + 1)); done
  echo "$n"
}

encender() {
  local p=$1 carpeta motivo n
  carpeta=$(carpeta_de "$p")
  export CARPETA=workspace ENTRADA=entrada FIREWALL_RED
  FIREWALL_RED=$(red_de "$p")
  if [ -n "$carpeta" ]; then
    if motivo=$(carpeta_peligrosa "$carpeta" "$p"); then
      fallo "No se comparte la carpeta $carpeta"
      nota "Motivo: $motivo"
      return 1
    fi
    # Se guardó la ruta real: si ahora no lo es, algo de la ruta se ha cambiado por un enlace.
    if [ "$(realpath -m -- "$carpeta")" != "$carpeta" ]; then
      fallo "La carpeta compartida $carpeta ahora es o pasa por un enlace a otra carpeta"
      nota "Por seguridad no se comparte. Revisa la ruta o borra el proyecto."
      return 1
    fi
    if [ ! -d "$carpeta" ]; then
      fallo "No existe la carpeta compartida del proyecto: $carpeta"
      nota "Si la has movido, vuelve a crearla en su sitio o borra el proyecto."
      return 1
    fi
    if [ "$(modo_carpeta "$p")" = lectura ]; then ENTRADA=$carpeta; else CARPETA=$carpeta; fi
  fi
  n=$(desplazamiento "$p")
  export PROYECTO=$p PUERTO_3000=$((3000 + n)) PUERTO_5173=$((5173 + n)) PUERTO_8080=$((8080 + n))
  if ! esperar "Encendiendo el proyecto $p" compose -p "$(nombre_compose "$p")" up -d --wait workspace; then
    echo
    nota "Causas habituales: un puerto ocupado ($PUERTO_3000, $PUERTO_5173, $PUERTO_8080) o un problema del cortafuegos."
    nota "Registro completo: docker logs $(contenedor "$p")"
    return 1
  fi
}

# ─── Copias de seguridad ──────────────────────────────────────────────────────
# Dentro del contenedor, como root, en un volumen al que el agente no llega (scripts/copias).

copias() { dk exec -u root "$(contenedor "$1")" copias "${@:2}"; }

copia_antes() {
  local r
  if ! esperar -s "Copia de seguridad del proyecto" exec -u root "$(contenedor "$1")" copias crear; then
    aviso "No se pudo hacer la copia de seguridad antes de abrir la sesión"
    r=$(leer "¿Abrir igualmente? (s/N)")
    [[ $r == [sS]* ]] || return 1
  fi
}

menu_copias() {
  local p=$1 lista=() i op nombre tam fecha r
  while true; do
    # Sin la cabecera grande: así las 15 copias caben en 30 líneas.
    clear 2>/dev/null || true
    printf '\n   %sCOPIAS DE SEGURIDAD DEL PROYECTO %s%s\n' "$NEGRITA" "$p" "$NORMAL"
    nota "Se hace una antes de cada sesión, si hubo cambios. Se guardan las 15 últimas,"
    nota "fuera del alcance del agente: aunque lo borre todo, puedes volver atrás."
    nota "No incluyen node_modules ni .venv (se reinstalan con npm install o pip)."
    mapfile -t lista < <(copias "$p" listar | grep '|')
    echo
    if [ "${#lista[@]}" = 0 ]; then nota "Todavía no hay ninguna copia."; fi
    for i in "${!lista[@]}"; do
      nombre=${lista[$i]%%|*} tam=${lista[$i]#*|}
      fecha=$nombre
      if [[ $nombre =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})_([0-9]{2})([0-9]{2})[0-9]{2}_(.*)$ ]]; then
        # El nombre lleva la hora UTC.
        fecha="$(date -d "${nombre:0:10} ${nombre:11:2}:${nombre:13:2} UTC" '+%d/%m/%Y  %H:%M')   (${BASH_REMATCH[6]})"
      fi
      printf '     %s%-2s%s %-44s%s\n' "$CIAN" $((i + 1)) "$NORMAL" "$fecha" "$tam"
    done
    echo
    opcion C "Copiar ahora" "Guarda el estado actual del proyecto"
    opcion 0 "Volver"
    echo
    op=$(leer "Número de una copia para restaurarla, o una opción:")
    op=${op// /}; op=${op^^}
    case "$op" in
      "" | 0) return ;;
      C) echo; copias "$p" crear manual | while IFS= read -r l; do nota "$l"; done; sleep 2 ;;
      *)
        if [[ $op =~ ^[0-9]+$ ]] && [ "$op" -ge 1 ] && [ "$op" -le "${#lista[@]}" ]; then
          nombre=${lista[$((op - 1))]%%|*}
          echo
          aviso "El proyecto volverá a como estaba en esa copia"
          nota "Antes se guarda una copia del estado actual, así que también se puede deshacer."
          nota "Cierra Claude Code y las demás herramientas abiertas de este proyecto antes."
          r=$(leer "¿Restaurar? (s/N)")
          if [[ $r == [sS]* ]]; then
            copias "$p" restaurar "$nombre" | while IFS= read -r l; do nota "$l"; done
            pausa
          fi
        else
          esperar_tecla "Opción no válida: '$op'" "Escribe el número de una copia, C o 0."
        fi ;;
    esac
  done
}

# ─── Red de cada proyecto ─────────────────────────────────────────────────────
# "<nombre>.red" guarda la elección propia del proyecto; sin ese archivo usa la general
# (.env). "cerrada" es sin internet: solo tiene sentido con un modelo local.

declare -A NOMBRE_RED=(
  [estricta]="estricta: solo Anthropic"
  [normal]="normal: Anthropic, GitHub, npm y PyPI"
  [cerrada]="sin conexión: no sale nada, ni a Anthropic")

red_de() {
  local r
  if [ -f "$DIR_PROYECTOS/$1.red" ]; then
    r=$(tr -d '[:space:]' <"$DIR_PROYECTOS/$1.red")
    case "$r" in normal | estricta | cerrada) echo "$r" ;; *) echo estricta ;; esac
  else
    echo "$RED"
  fi
}

fijar_red() { mkdir -p "$DIR_PROYECTOS" && echo "$2" >"$DIR_PROYECTOS/$1.red"; }

menu_red() {
  local p=$1 op nueva=""
  banner
  printf '\n   %sINTERNET DEL PROYECTO %s%s\n' "$NEGRITA" "$p" "$NORMAL"
  nota "Ahora: ${NOMBRE_RED[$(red_de "$p")]}"
  nota "El cambio es solo para este proyecto."
  echo
  opcion 1 "Estricta" "Solo Anthropic. Sin GitHub, npm ni PyPI"
  opcion 2 "Normal" "También GitHub, npm y PyPI, para instalar dependencias y subir código"
  if usa local; then opcion 3 "Sin conexión" "No sale nada. Solo funciona tu modelo local, no Claude"; fi
  opcion 0 "Volver"
  echo
  op=$(leer "Elige una opción y pulsa Enter:")
  case "${op// /}" in
    1) nueva=estricta ;;
    2) nueva=normal ;;
    3) if usa local; then nueva=cerrada; fi ;;
  esac
  if [ -z "$nueva" ] || [ "$nueva" = "$(red_de "$p")" ]; then return 0; fi
  echo
  aviso "Se reinicia el proyecto: guarda y cierra antes lo que tengas abierto en él"
  nota "Los archivos y las conversaciones se conservan (para seguir: ia claude -c)."
  if [[ $(leer "¿Cambiar? (S/n)") == [nN]* ]]; then return 0; fi
  fijar_red "$p" "$nueva"
  echo
  encender "$p"
}

# Proyectos encendidos con una red o un acceso al equipo distintos de los elegidos ahora.
sin_aplicar() {
  local p e vscode=0
  if usa vscode; then vscode=1; fi
  while IFS= read -r p; do
    if ! encendido "$p"; then continue; fi
    e=$(dk inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$(contenedor "$p")")
    [ -n "$e" ] || continue
    if ! grep -qxF "FIREWALL_RED=$(red_de "$p")" <<<"$e" || ! grep -qxF "LOCAL_URL=$URL_LOCAL" <<<"$e" \
       || ! grep -qxF "FIREWALL_VSCODE=$vscode" <<<"$e"; then echo "$p"; fi
  done < <(proyectos)
}

# Un cambio de red no vale para un proyecto encendido hasta que se reinicia: se avisa.
aplicar_ahora() {
  local lista=() p
  mapfile -t lista < <(sin_aplicar)
  if [ "${#lista[@]}" = 0 ]; then return; fi
  echo
  aviso "Siguen con la configuración anterior: ${lista[*]}"
  nota "Para aplicar el cambio hay que reiniciarlos. Se cierra lo que tengas abierto en"
  nota "ellos; los archivos y las conversaciones se conservan."
  if [[ $(leer "¿Reiniciarlos ahora? (S/n)") == [nN]* ]]; then
    nota "Se aplicará cuando vuelvas a abrir cada proyecto."
    sleep 2
    return
  fi
  for p in "${lista[@]}"; do
    if ! encender "$p"; then esperar_tecla "No se pudo reiniciar $p" "Revisa los mensajes de arriba."; fi
  done
}

# ─── Secretos ─────────────────────────────────────────────────────────────────

# Antes de que un agente vea una carpeta o un archivo: busca claves y contraseñas en un
# contenedor aparte, sin red y en solo lectura (scripts/secretos). 1 = no seguir.
revisar_secretos() {
  local ruta=$1 destino=/x salida st n l
  if [ ! -d "$ruta" ]; then destino="/x/$(basename "$ruta")"; fi
  printf '         Buscando claves y contraseñas...'
  salida=$(dk run --rm --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
    -u "$(id -u):$(id -g)" -v "$ruta:$destino:ro" --entrypoint secretos "$(imagen)" /x)
  st=$?
  printf '\r%78s\r' ''
  n=$(grep -c '|' <<<"$salida")
  if [ "$st" = 0 ] && [ "$n" = 0 ]; then
    ok "No se han encontrado claves ni contraseñas conocidas"
    nota "Es una ayuda, no una garantía: no reconoce datos personales. Échale un vistazo tú."
    return 0
  fi
  if [ "$n" -gt 0 ]; then
    aviso "Hay $n archivo(s) que parecen secretos, y el agente podría leerlos:"
    while IFS= read -r l; do nota "- ${l#*|}  (${l%%|*})"; done < <(head -n 10 <<<"$salida")
    if [ "$n" -gt 10 ]; then nota "- ... y $((n - 10)) más"; fi
    nota "Lo mejor es sacarlos de ahí antes de seguir."
  fi
  if [ "$st" = 3 ]; then aviso "No se ha revisado todo: la carpeta es muy grande o tiene archivos que no se pueden leer"
  elif [ "$st" != 0 ]; then aviso "No se ha podido revisar si hay claves o contraseñas"; fi
  [[ $(leer "¿Seguir igualmente? (s/N)") == [sS]* ]]
}

# ─── Meter y sacar archivos ───────────────────────────────────────────────────

menu_archivos() {
  local p=$1 op
  while true; do
    banner
    printf '\n   %sARCHIVOS DEL PROYECTO %s%s\n' "$NEGRITA" "$p" "$NORMAL"
    nota "Copia archivos entre tu equipo y el proyecto sin compartir ninguna carpeta."
    echo
    opcion 1 "Meter en el proyecto" "Copia un archivo o una carpeta de tu equipo. El original no se toca"
    opcion 2 "Sacar del proyecto" "Guarda todo en un ZIP en tu carpeta de descargas"
    opcion 0 "Volver"
    echo
    op=$(leer "Elige una opción y pulsa Enter:")
    case "${op// /}" in
      1) meter_archivos "$p" ;;
      2) sacar_archivos "$p" ;;
      "" | 0) return ;;
      *) esperar_tecla "Opción no válida: '$op'" "Escribe 1, 2 o 0." ;;
    esac
  done
}

meter_archivos() {
  local p=$1 ruta motivo nombre c
  echo
  nota "Escribe la ruta o arrastra el archivo o la carpeta a esta ventana."
  ruta=$(leer "Archivo o carpeta (Enter para cancelar):")
  # Las terminales ponen comillas y espacios al arrastrar.
  ruta="${ruta#"${ruta%%[![:space:]]*}"}"; ruta="${ruta%"${ruta##*[![:space:]]}"}"
  ruta=${ruta#[\'\"]}; ruta=${ruta%[\'\"]}
  [ -n "$ruta" ] || return
  ruta=${ruta/#\~/$HOME}
  if [ ! -e "$ruta" ]; then esperar_tecla "No existe" "$ruta"; return; fi
  ruta=$(realpath -- "$ruta")
  if [ -d "$ruta" ] && motivo=$(carpeta_peligrosa "$ruta" "$p"); then esperar_tecla "No se puede copiar esa carpeta" "Motivo: $motivo"; return; fi
  echo
  revisar_secretos "$ruta" || return
  c=$(contenedor "$p")
  nombre=$(basename "$ruta")
  if dk exec -u node "$c" test -e "/workspace/$nombre"; then
    esperar_tecla "El proyecto ya tiene '$nombre'" "Cámbiale el nombre y vuelve a intentarlo: así no se pierde lo que hay."
    return
  fi
  if tar -C "$(dirname "$ruta")" -cf - -- "$nombre" 2>/dev/null | docker exec -i -u node "$c" tar -C /workspace -xf - 2>/dev/null; then
    ok "Copiado en el proyecto: $nombre"
    sleep 2
  else
    esperar_tecla "No se pudo copiar" "Comprueba que puedas leer esos archivos y que haya espacio en el disco."
  fi
}

sacar_archivos() {
  local p=$1 c salida descargas zip l
  c=$(contenedor "$p")
  echo
  nota "Preparando el ZIP (sin .git, node_modules ni .venv)..."
  if ! salida=$(dk exec -u root "$c" actividad zip); then esperar_tecla "No se pudo crear el ZIP" "$salida"; return; fi
  descargas=$(xdg-user-dir DOWNLOAD 2>/dev/null || true)
  if [ ! -d "$descargas" ]; then descargas=$HOME; fi
  zip="$descargas/bulkhead-$p-$(date +%Y%m%d-%H%M%S).zip"
  if ! dk cp "$c:/copias/.exportar.zip" "$zip" >/dev/null; then
    dk exec -u root "$c" rm -f /copias/.exportar.zip
    esperar_tecla "No se pudo guardar el ZIP" "$zip"
    return
  fi
  dk exec -u root "$c" rm -f /copias/.exportar.zip
  ok "Guardado: $zip"
  while IFS= read -r l; do nota "$l"; done <<<"$salida"
  echo
  pausa
}

ver_actividad() {
  local l desfase
  banner
  printf '\n   %sACTIVIDAD DEL PROYECTO %s%s\n' "$NEGRITA" "$1" "$NORMAL"
  nota "Qué archivos han cambiado y a dónde se ha intentado conectar."
  echo
  # Hora local en formato POSIX (signo al revés): la imagen no tiene zonas horarias.
  desfase=$(date +%:z)
  if [[ $desfase == -* ]]; then desfase="+${desfase#-}"; else desfase="-${desfase#+}"; fi
  dk exec -u root -e "TZ=LOC$desfase" "$(contenedor "$1")" actividad | while IFS= read -r l; do escribir 0 "     $l"; done
  echo
  nota "¿Algo que no esperabas? Con la opción 9 vuelves a una copia anterior."
  echo
  pausa "Pulsa Enter para volver al menú"
}

# Versión publicada más nueva que esta, o nada. Solo consulta un número en GitHub, sin
# enviar nada. AVISAR_VERSION=no en .env lo desactiva.
version_nueva() {
  local t
  if [ "$(leer_env AVISAR_VERSION)" = no ]; then return; fi
  t=$(curl -sf --max-time 3 https://api.github.com/repos/abarriuso/bulkhead/releases/latest </dev/null \
    | sed -n 's/.*"tag_name": *"v\([0-9]*\)".*/\1/p' | head -n 1)
  if [ -n "$t" ] && [ "$t" -gt "$VERSION_IMAGEN" ]; then echo "$t"; fi
}

# ─── Herramientas ─────────────────────────────────────────────────────────────

# Abre la herramienta en esta terminal; al cerrarla se vuelve al menú.
abrir() {
  local p=$1
  shift
  copia_antes "$p" || return
  docker exec -it -u node -w /workspace "$(contenedor "$p")" "$@"
}

aqui() { docker exec -it -u node -w /workspace "$(contenedor "$1")" "${@:2}"; }

abrir_vscode() {
  local p=$1 c img base hex
  if ! command -v code >/dev/null; then
    esperar_tecla "VS Code no está instalado" "Instálalo desde https://code.visualstudio.com y vuelve a elegir esta opción."
    return
  fi
  copia_antes "$p" || return
  c=$(contenedor "$p")
  # VS Code se conecta al contenedor ya encendido como el usuario node, en /workspace.
  base="$HOME/.config/Code/User/globalStorage/ms-vscode-remote.remote-containers"
  img=$(dk inspect --format '{{.Config.Image}}' "$c")
  mkdir -p "$base/imageConfigs" "$base/nameConfigs"
  echo '{ "workspaceFolder": "/workspace", "remoteUser": "node" }' >"$base/nameConfigs/$c.json"
  if [ -n "$img" ]; then
    img=${img//\//%2f}
    echo '{ "workspaceFolder": "/workspace", "remoteUser": "node" }' >"$base/imageConfigs/${img//:/%3a}.json"
  fi
  echo
  nota "La primera vez instala la extensión Dev Containers y tarda un poco más."
  code --install-extension ms-vscode-remote.remote-containers >/dev/null 2>&1
  hex=$(printf '%s' "$c" | od -An -tx1 | tr -d ' \n')
  code --folder-uri "vscode-remote://attached-container+$hex/workspace" >/dev/null 2>&1 &
  ok "VS Code abierto en el proyecto $p"
  sleep 2
}

menu_proyecto() {
  local p=$1 c estado modelo api gh carpeta lectura op riesgo n redp claude color
  if ! encender "$p"; then esperar_tecla "No se pudo encender el proyecto $p" "Revisa los mensajes de arriba."; return; fi
  c=$(contenedor "$p")
  n=$(desplazamiento "$p")
  while true; do
    # Sin la cabecera grande: con todo activado, el menú ocupa justo 30 líneas.
    clear 2>/dev/null || true
    printf '   Comprobando el estado...'
    estado=$(dk exec -u node "$c" ia --estado)
    printf '\r%78s\r' ''
    IFS='|' read -r modelo api gh <<<"$estado"
    carpeta=$(carpeta_de "$p")
    redp=$(red_de "$p")
    claude=0
    if usa claude && [ "$redp" != cerrada ]; then claude=1; fi
    lectura=0
    if [ -n "$carpeta" ] && [ "$(modo_carpeta "$p")" = lectura ]; then lectura=1; fi

    printf '   %sPROYECTO%s  %s%s%s\n' "$CIAN" "$NORMAL" "$NEGRITA" "$p" "$NORMAL"
    if [ "$lectura" = 1 ]; then dato Archivos "dentro de Docker  ·  lee $carpeta en /entrada (solo lectura)" "$VERDE"
    elif [ -n "$carpeta" ]; then dato Archivos "$carpeta  (carpeta compartida con el equipo)" "$AMARILLO"
    else dato Archivos "dentro de Docker, aislados de tu equipo" "$VERDE"; fi
    dato Navegador "http://localhost:$((3000 + n))   :$((5173 + n))   :$((8080 + n))"
    dato "" "(dentro del proyecto son los puertos 3000, 5173 y 8080)"
    if [ "$redp" = normal ]; then color=$AMARILLO; else color=$VERDE; fi
    dato Internet "${NOMBRE_RED[$redp]} (opción I)" "$color"
    if [ "$redp" = normal ]; then
      if [ -n "$gh" ]; then dato GitHub "conectado como $gh" "$VERDE"
      else dato GitHub "sin conectar (opción 6)"; fi
    fi
    dato Copias "automáticas, fuera del alcance del agente (opción 9)" "$VERDE"
    if usa local; then dato "Modelo local" "${modelo:-desconocido}"; fi
    if [ "$claude" = 1 ]; then dato "API Anthropic" "${api:-desconocido}"; fi
    if [ -n "$carpeta" ] && [ "$lectura" = 0 ]; then
      while IFS= read -r riesgo; do [ -n "$riesgo" ] && aviso "En la carpeta compartida hay $riesgo"; done < <(riesgos_carpeta "$carpeta")
    fi

    seccion "TRABAJAR CON IA"
    if [ "$claude" = 1 ]; then
      opcion 1 "Claude Code" "Con tu cuenta de Claude (Pro, Max o Team)"
      opcion 2 "Claude Code autónomo" "No pide permiso. Solo proyectos de confianza"
    fi
    if usa local; then opcion 3 "OpenCode local" "Con tu modelo local: gratis y en tu equipo"; fi
    grupo "HERRAMIENTAS"
    opcion 4 "Terminal" "Línea de comandos: git, gh, npm, python..."
    if usa vscode; then opcion 5 "VS Code" "Abre el proyecto en el editor"; fi
    if [ "$redp" = normal ]; then opcion 6 "Conectar GitHub" "Para repositorios privados y subir cambios"; fi
    opcion F "Archivos" "Mete archivos en el proyecto, o sácalos"
    grupo "CONTROL"
    opcion 9 "Copias de seguridad" "Vuelve a como estaba antes de una sesión"
    opcion V "Ver actividad" "Cambios y conexiones, también las bloqueadas"
    opcion I "Internet" "A dónde puede conectarse este proyecto"
    if [ "$claude" = 1 ] || usa local; then
      grupo "AVANZADO"
      if [ "$claude" = 1 ]; then opcion 7 "Claude Code con API" "Pago por uso, con ANTHROPIC_API_KEY en .env"; fi
      if usa local; then opcion 8 "Modelos locales" "Lista los modelos del servidor local"; fi
    fi
    opcion 0 "Volver a proyectos" "El proyecto sigue encendido"
    nota "Cada herramienta se abre en esta terminal; al cerrarla vuelves aquí."
    echo
    op=$(leer "Elige una opción y pulsa Enter:")
    op=${op// /}; op=${op^^}
    if { [[ $op == [127] ]] && [ "$claude" = 0 ]; } || { [[ $op == [38] ]] && ! usa local; } \
       || { [ "$op" = 5 ] && ! usa vscode; } || { [ "$op" = 6 ] && [ "$redp" != normal ]; }; then
      op="?$op"
    fi
    case "$op" in
      "") ;;
      1) abrir "$p" ia claude ;;
      2) abrir "$p" ia auto ;;
      3)
        case "$modelo" in
          "sin servidor" | "sin modelo cargado" | desconocido | desactivado | "")
            if [ "$LLAMACPP" = 1 ]; then esperar_tecla "El modelo local aún no está listo" "llama.cpp puede estar descargando el modelo. Míralo con: docker compose logs -f llamacpp"
            else esperar_tecla "No hay modelo local" "Arranca el servidor del modelo y carga un modelo (opción R del menú principal)."; fi ;;
          *) abrir "$p" ia local ;;
        esac ;;
      4) abrir "$p" bash ;;
      5) abrir_vscode "$p" ;;
      6) echo; aqui "$p" ia github; pausa "Pulsa Enter para volver al menú" ;;
      7)
        if [ "$api" = configurada ]; then abrir "$p" ia claude-api
        else esperar_tecla "Falta la clave de API" "Añade ANTHROPIC_API_KEY=tu-clave en el archivo .env de esta carpeta y vuelve a ejecutar iniciar.sh."; fi ;;
      8) echo; dk exec -u node "$c" ia modelos | while IFS= read -r l; do nota "$l"; done; echo; pausa "Pulsa Enter para volver al menú" ;;
      9) menu_copias "$p" ;;
      F) menu_archivos "$p" ;;
      V) ver_actividad "$p" ;;
      I) if ! menu_red "$p"; then esperar_tecla "No se pudo reiniciar el proyecto $p" "Revisa los mensajes de arriba."; return; fi ;;
      0) return ;;
      *) esperar_tecla "Opción no válida: '${op#\?}'" "Escribe un número o una letra del menú y pulsa Enter." ;;
    esac
  done
}

nuevo_proyecto() {
  local nombre url="" donde red_propia=""
  banner
  printf '\n   %sNUEVO PROYECTO%s\n' "$NEGRITA" "$NORMAL"
  nota "Cada proyecto tiene su propio contenedor: sus archivos, sus puertos, sus"
  nota "sesiones y su historial de git. Los agentes de un proyecto no ven los de otro."
  echo
  nota "Nombre corto en minúsculas, sin espacios ni tildes. Ejemplos: web, tienda, mi-app"
  nombre=$(leer "Nombre (Enter para cancelar):")
  nombre=$(tr '[:upper:]' '[:lower:]' <<<"${nombre// /}")
  [ -n "$nombre" ] || return
  if ! [[ $nombre =~ $NOMBRE_VALIDO ]] || [ "$nombre" = general ]; then
    esperar_tecla "Nombre no válido: '$nombre'" "Usa letras minúsculas, números y guiones, empezando por una letra (máximo 30)."
    return
  fi
  if grep -qx "$nombre" < <(proyectos); then esperar_tecla "Ya existe un proyecto llamado '$nombre'" "Elige otro nombre."; return; fi
  echo
  nota "¿Partes de un repositorio que ya existe? Pega su dirección"
  nota "(por ejemplo https://github.com/usuario/repo) o pulsa Enter para empezar de cero."
  url=$(leer "Repositorio:")
  url=${url// /}
  if [ -n "$url" ] && red_estricta; then
    echo
    aviso "Para descargarlo, este proyecto necesita internet normal (GitHub, npm y PyPI)"
    nota "Solo cambia en este proyecto. Puedes volver a estricta después, con la opción I."
    if [[ $(leer "¿Usar internet normal en este proyecto? (S/n)") == [nN]* ]]; then return; fi
    red_propia=normal
  fi
  seccion "¿DÓNDE GUARDAR LOS ARCHIVOS?"
  opcion 1 "Dentro de Docker" "Recomendado. Lo más seguro: el agente no llega a nada de tu equipo"
  opcion 2 "Carpeta, solo lectura" "El agente lee una carpeta tuya pero no puede cambiarla ni borrarla"
  opcion 3 "Carpeta compartida" "Lee y escribe en una carpeta tuya. La que menos aísla"
  echo
  donde=$(leer "Elige 1, 2 o 3 (Enter = 1):")
  case "${donde// /}" in
    2) elegir_carpeta "$nombre" lectura || return ;;
    3) elegir_carpeta "$nombre" escritura || return ;;
  esac
  echo
  if [ -n "$red_propia" ]; then fijar_red "$nombre" "$red_propia"; fi
  if ! encender "$nombre"; then
    rm -f "$DIR_PROYECTOS/$nombre.carpeta" "$DIR_PROYECTOS/$nombre.red"
    esperar_tecla "No se pudo crear el proyecto" "Revisa los mensajes de arriba."
    return
  fi
  if ! aqui "$nombre" ia preparar "$url" && [ -n "$url" ]; then
    echo
    if [[ $(leer "¿Conectar tu cuenta de GitHub y volver a intentarlo? (S/n)") != [nN]* ]]; then
      echo
      if aqui "$nombre" ia github --de-nuevo; then aqui "$nombre" ia preparar "$url"; fi
    fi
  fi
  echo
  pausa "Pulsa Enter para abrir el proyecto"
  menu_proyecto "$nombre"
}

borrar_proyecto() {
  local p conf carpeta pendiente
  banner
  printf '\n   %sBORRAR UN PROYECTO%s\n' "$NEGRITA" "$NORMAL"
  nota "Se borran el contenedor, todos los archivos del proyecto, sus sesiones y sus copias."
  nota "No se puede deshacer."
  nota "Lo que esté subido a GitHub no se pierde."
  echo
  p=$(leer "Nombre del proyecto (Enter para cancelar):")
  p=$(tr '[:upper:]' '[:lower:]' <<<"${p// /}")
  [ -n "$p" ] || return
  if ! grep -qx "$p" < <(proyectos); then esperar_tecla "No hay ningún proyecto llamado '$p'"; return; fi
  echo
  if encender "$p"; then
    pendiente=$(dk exec -u node "$(contenedor "$p")" ia pendiente)
    if [ -n "$pendiente" ]; then
      echo
      aviso "Este proyecto tiene trabajo que se perdería:"
      while IFS= read -r l; do nota "- $l"; done <<<"$pendiente"
      nota "Para guardarlo, pídele a Claude Code: 'sube todos los cambios a GitHub'."
    fi
  fi
  echo
  conf=$(leer "Para confirmar, escribe otra vez el nombre del proyecto:")
  if [ "$(tr '[:upper:]' '[:lower:]' <<<"${conf// /}")" != "$p" ]; then esperar_tecla "Cancelado" "No se ha borrado nada."; return; fi
  # Nunca "docker compose down -v": borraría también los modelos compartidos.
  dk rm -f "$(contenedor "$p")" >/dev/null
  for v in workspace home entrada copias; do dk volume rm "$(nombre_compose "$p")_$v" >/dev/null; done
  carpeta=$(carpeta_de "$p")
  rm -f "$DIR_PROYECTOS/$p.carpeta" "$DIR_PROYECTOS/$p.red"
  ok "Proyecto $p borrado"
  if [ -n "$carpeta" ]; then nota "La carpeta compartida $carpeta no se ha tocado: bórrala tú si ya no la quieres."; fi
  sleep 2
}

abrir_openwebui() {
  banner
  printf '\n   %sOPEN WEBUI%s\n' "$NEGRITA" "$NORMAL"
  nota "Chat con tu modelo local en el navegador. No es un agente: no ve tus proyectos."
  nota "La primera vez pide crear una cuenta, que se guarda solo en este equipo."
  echo
  if ! esperar "Encendiendo Open WebUI" compose "${PROFILES[@]}" --profile openwebui up -d --wait openwebui; then
    esperar_tecla "No se pudo encender Open WebUI" "Causa habitual: el puerto 3100 está ocupado por otro programa." "Registro completo: docker compose logs openwebui"
    return
  fi
  abrir_url http://localhost:3100
  ok "Abierto en el navegador: http://localhost:3100"
  sleep 3
}

parar_todo() {
  local ids
  mapfile -t ids < <(dk ps --format '{{.ID}} {{.Names}}' | awk -v p="$PREFIJO" '$2 ~ "^" p "(-[a-z0-9-]+)?-(workspace|llamacpp|openwebui)-[0-9]+$" {print $1}')
  echo
  if [ "${#ids[@]}" -gt 0 ]; then esperar "Apagando ${#ids[@]} contenedor(es)" stop "${ids[@]}"; fi
  ok "Todo apagado. Para volver, ejecuta ./iniciar.sh"
}

actualizar() {
  local p
  banner
  printf '\n   %sACTUALIZAR EL ENTORNO%s\n' "$NEGRITA" "$NORMAL"
  nota "Descarga las últimas versiones de Claude Code, OpenCode y las herramientas."
  nota "Tus proyectos y sesiones no se tocan."
  echo
  if ! preparar_imagen --actualizar; then esperar_tecla "No se pudo actualizar" "Revisa los mensajes de arriba."; return; fi
  if [ "$LLAMACPP" = 1 ]; then esperar "Actualizando llama.cpp" compose --profile llamacpp pull llamacpp; fi
  while IFS= read -r p; do if encendido "$p"; then encender "$p"; fi; done < <(proyectos)
  esperar_tecla "Entorno actualizado" "Las herramientas que ya estaban abiertas usan la versión anterior hasta que las cierres."
}

# La clave de API solo se toma de .env, nunca de una variable de la sesión. Compose no
# recrea un contenedor si solo cambia un secreto: su huella va en una etiqueta.
preparar_docker() {
  local clave
  unset ANTHROPIC_API_KEY
  clave=$(leer_env ANTHROPIC_API_KEY)
  export CLAVE_HUELLA=""
  if [ -n "$clave" ]; then CLAVE_HUELLA=$(printf '%s' "$clave" | sha256sum | cut -c1-16); fi
  if [ "$LLAMACPP" = 0 ]; then dk compose --profile llamacpp stop llamacpp >/dev/null; fi
  if ! usa chat; then dk compose --profile openwebui stop openwebui >/dev/null; fi
}

menu_proyectos() {
  local lista=() i op p nueva ancho
  nueva=$(version_nueva)
  while true; do
    banner
    if [ -n "$nueva" ]; then
      echo
      aviso "Hay una versión nueva de bulkhead ($nueva; tienes la $VERSION_IMAGEN)"
      nota "Para actualizar: git pull y vuelve a ejecutar ./iniciar.sh"
    fi
    mapfile -t lista < <(proyectos)
    seccion "TUS PROYECTOS"
    if [ "${#lista[@]}" = 0 ]; then nota "Todavía no tienes ninguno. Crea el primero con la opción N."; fi
    ancho=24
    for p in "${lista[@]}"; do if [ $((${#p} + 2)) -gt "$ancho" ]; then ancho=$((${#p} + 2)); fi; done
    for i in "${!lista[@]}"; do
      p=${lista[$i]}
      printf '     %s%-2s%s %s%-*s%s' "$CIAN" $((i + 1)) "$NORMAL" "$NEGRITA" "$ancho" "$p" "$NORMAL"
      if encendido "$p"; then printf '%sencendido%s   http://localhost:%s\n' "$VERDE" "$NORMAL" "$(puerto_actual "$p")"
      else echo apagado; fi
    done
    echo
    opcion N "Nuevo proyecto" "Vacío, a partir de un repositorio o de una carpeta tuya"
    opcion B "Borrar un proyecto" "Avisa si hay cambios sin subir a GitHub"
    if usa chat; then opcion W "Open WebUI" "Chat con tu modelo local en el navegador"; fi
    opcion R "Qué uso y requisitos" "Cambia lo que usas y mira qué falta por instalar"
    opcion A "Actualizar" "Últimas versiones de Claude Code y OpenCode"
    opcion P "Apagar todo" "Apaga todos los proyectos. No se pierde nada"
    opcion 0 "Salir" "Los proyectos encendidos siguen funcionando"
    echo
    op=$(leer "Elige un proyecto (número) o una opción (letra) y pulsa Enter:")
    op=${op// /}; op=${op^^}
    if [[ $op =~ ^[0-9]+$ ]] && [ "$op" -ge 1 ] && [ "$op" -le "${#lista[@]}" ]; then
      menu_proyecto "${lista[$((op - 1))]}"
      continue
    fi
    case "$op" in
      "") ;;
      N) nuevo_proyecto ;;
      B) if [ "${#lista[@]}" -gt 0 ]; then borrar_proyecto; else esperar_tecla "No hay proyectos que borrar"; fi ;;
      W) if usa chat; then abrir_openwebui; else esperar_tecla "El chat en el navegador no está activado" "Actívalo con la opción R."; fi ;;
      R) pantalla_requisitos siempre; preparar_docker; aplicar_ahora ;;
      A) actualizar ;;
      P) parar_todo; return ;;
      0) echo; nota "Los proyectos encendidos siguen funcionando. Para volver, ejecuta ./iniciar.sh"; return ;;
      *) esperar_tecla "Opción no válida: '$op'" "Escribe el número de un proyecto o una de las letras y pulsa Enter." ;;
    esac
  done
}

ayuda() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
}

# ─── Arranque ─────────────────────────────────────────────────────────────────

ELEGIR=0 COMPROBAR=0
while [ $# -gt 0 ]; do
  case "$1" in
    --elegir) ELEGIR=1 ;;
    --llamacpp) FORZADO=llamacpp ;;
    --comprobar) COMPROBAR=1 ;;
    --validar-carpeta)
      if motivo=$(carpeta_peligrosa "${2:-}" ""); then echo "No: $motivo"; exit 1; fi
      echo "Sí"; exit 0 ;;
    -h | --help) ayuda; exit 0 ;;
    *) echo "Opción desconocida: $1"; ayuda; exit 1 ;;
  esac
  shift
done

if [ "$(id -u)" = 0 ]; then
  echo "No ejecutes bulkhead como root ni con sudo: usa tu usuario normal."
  exit 1
fi
for orden in curl realpath sed awk; do
  if ! command -v "$orden" >/dev/null; then echo "Falta '$orden': instálalo con el gestor de paquetes de tu sistema."; exit 1; fi
done
if [ ! -f "$DIR/docker-compose.yml" ]; then
  echo "Faltan archivos junto a este script: descarga el repositorio completo."
  exit 1
fi
if [ ! -f "$ENVF" ]; then
  (umask 077 && cp "$DIR/.env.example" "$ENVF")
fi
# docker-compose.yml entrega la clave como secreto y Compose exige que la variable exista.
if ! grep -qE '^[[:space:]]*(export[[:space:]]+)?ANTHROPIC_API_KEY[[:space:]]*[=:]' "$ENVF"; then fijar_env ANTHROPIC_API_KEY ""; fi

cargar_usos
if [ "$COMPROBAR" = 1 ]; then
  if [ -z "$USOS" ]; then USOS=claude; fi
  aplicar_usos
  requisitos
  for i in "${!REQ_NOMBRE[@]}"; do printf '%-7s %s %s\n' "${REQ_ESTADO[$i]}" "$(ancho "${REQ_NOMBRE[$i]}" 28)" "${REQ_DETALLE[$i]}"; done
  [ "$(pendientes)" = 0 ]
  exit
fi
if [ "$ELEGIR" = 1 ] || [ -z "$USOS" ]; then elegir_usos; else aplicar_usos; fi

if ! pantalla_requisitos; then
  echo
  nota "Cuando quieras seguir, vuelve a ejecutar ./iniciar.sh: la lista recuerda lo que elegiste."
  exit 0
fi
preparar_docker
aplicar_ahora
menu_proyectos
