#!/usr/bin/env bash
#
# Verifica TaskFlow API de punta a punta contra la semilla del perfil h2, y la apaga siempre.
#
# Flujo:
#   1. Empaqueta el jar con Maven, sin tests (mvn -q package -DskipTests).
#   2. Arranca el jar en segundo plano con el perfil h2, escuchando solo en 127.0.0.1.
#   3. Espera a que GET /info responda y a que termine la semilla (login de ana y GET /tasks/9):
#      reintenta cada 2 s hasta ESPERA_MAX_SEG, no duerme un tiempo fijo.
#   4. Compara siete respuestas con los valores de la semilla.
#   5. Apaga la app siempre (al terminar o al recibir Ctrl+C / SIGTERM) y comprueba que el puerto
#      ya no responde.
#
# Imprime una linea [OK] o [FALLA] por comprobacion. Termina con codigo 0 si todo paso y 1 si no.
# Los logs quedan en target/verificar-<puerto>-*.log (target/ no se versiona).
#
# Uso:
#   ./.github/skills/verificar-taskflow/verificar.sh [PUERTO] [ESPERA_MAX_SEG]
#   ./.github/skills/verificar-taskflow/verificar.sh [-p|--puerto 8080] [-e|--espera-max-seg 120]

set -uo pipefail

PUERTO=8080
ESPERA_MAX_SEG=120

uso() {
    cat <<'EOF'
Uso: verificar.sh [opciones] [PUERTO] [ESPERA_MAX_SEG]

Opciones:
  -p, --puerto NUM           Puerto donde arranca la app (defecto: 8080)
  -e, --espera-max-seg NUM   Segundos maximos de espera para /info y semilla (defecto: 120)
  -h, --help                 Muestra esta ayuda
EOF
}

posicionales=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--puerto)
            [[ $# -ge 2 ]] || { echo "[FALLA] Falta valor para $1" >&2; exit 1; }
            PUERTO="$2"
            shift 2
            ;;
        -e|--espera-max-seg)
            [[ $# -ge 2 ]] || { echo "[FALLA] Falta valor para $1" >&2; exit 1; }
            ESPERA_MAX_SEG="$2"
            shift 2
            ;;
        -h|--help)
            uso
            exit 0
            ;;
        -*)
            echo "[FALLA] Opcion desconocida: $1" >&2
            uso >&2
            exit 1
            ;;
        *)
            posicionales+=("$1")
            shift
            ;;
    esac
done

if [[ ${#posicionales[@]} -ge 1 ]]; then PUERTO="${posicionales[0]}"; fi
if [[ ${#posicionales[@]} -ge 2 ]]; then ESPERA_MAX_SEG="${posicionales[1]}"; fi
if [[ ${#posicionales[@]} -gt 2 ]]; then
    echo "[FALLA] Demasiados argumentos posicionales." >&2
    uso >&2
    exit 1
fi

if ! [[ "$PUERTO" =~ ^[0-9]+$ ]] || (( PUERTO < 1 || PUERTO > 65535 )); then
    echo "[FALLA] Puerto invalido: $PUERTO" >&2
    exit 1
fi
if ! [[ "$ESPERA_MAX_SEG" =~ ^[0-9]+$ ]] || (( ESPERA_MAX_SEG < 1 )); then
    echo "[FALLA] EsperaMaxSeg invalido: $ESPERA_MAX_SEG" >&2
    exit 1
fi

for cmd in curl jq mvn; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "[FALLA] Falta la herramienta requerida: $cmd" >&2
        exit 1
    fi
done

if [[ -t 1 ]]; then
    VERDE=$'\033[0;32m'
    ROJO=$'\033[0;31m'
    RESET=$'\033[0m'
else
    VERDE=''
    ROJO=''
    RESET=''
fi

# La raiz del repositorio esta tres carpetas arriba de este script:
# <raiz>/.github/skills/verificar-taskflow/verificar.sh
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAIZ="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
BASE="http://127.0.0.1:${PUERTO}"
LOG_APP="${RAIZ}/target/verificar-${PUERTO}-app.log"
LOG_ERR="${RAIZ}/target/verificar-${PUERTO}-app-err.log"
LOG_BUILD="${RAIZ}/target/verificar-${PUERTO}-build.log"
TMP_BODY="$(mktemp)"

# ---------------------------------------------------------------------------------------------
# Valores esperados. Salen de src/main/java/com/taskflow/config/DataSeeder.java (perfil h2, la base
# se crea vacia y se siembra en cada arranque; las fechas son relativas a hoy):
#   proyecto 1: tareas 1-5  -> TODO 1,4,5 · IN_PROGRESS 3 · DONE 2 (fecha pasada, pero DONE: no vence)
#   proyecto 2: tareas 6-9  -> TODO 6 · IN_PROGRESS 7 (vencida ayer), 9 · DONE 8
#   proyecto 3: sin tareas
#   nombres: 1 «Plataforma TaskFlow», 2 «App Móvil», 3 «Migración Legacy»
#   sin responsable: tareas 4 y 6
# ---------------------------------------------------------------------------------------------
declare -A NOMBRES=(
    [1]='Plataforma TaskFlow'
    [2]='App Móvil'
    [3]='Migración Legacy'
)
ESPERADO_OVERDUE='7'
ESPERADO_UNASSIGNED='4,6'
declare -A ESPERADO_SUMMARY=(
    [1]='projectId=1 totalTasks=5 TODO=3 IN_PROGRESS=1 DONE=1 overdue=0'
    [2]='projectId=2 totalTasks=4 TODO=1 IN_PROGRESS=2 DONE=1 overdue=1'
    [3]='projectId=3 totalTasks=0 TODO=0 IN_PROGRESS=0 DONE=0 overdue=0'
)

fallas=0
oks=0
APP_PID=""
APP_DETENIDA=0
HTTP_CODE=0
HTTP_BODY=""

informar() {
    local nombre="$1"
    local obtenido="$2"
    local esperado_texto="$3"
    if [[ "$obtenido" == "$esperado_texto" ]]; then
        printf '%s[OK]    %s%s\n' "$VERDE" "$nombre" "$RESET"
        oks=$((oks + 1))
    else
        printf '%s[FALLA] %s%s\n' "$ROJO" "$nombre" "$RESET"
        printf '        esperaba: %s\n' "$esperado_texto"
        printf '        obtuve:   %s\n' "$obtenido"
        fallas=$((fallas + 1))
    fi
}

# Una peticion GET que nunca falla por codigos 4xx/5xx: deja el codigo en HTTP_CODE y el cuerpo en HTTP_BODY.
pedir() {
    local ruta="$1"
    local cabecera_auth="${2:-}"
    local codigo=""
    local curl_args=(-sS --max-time 10 -o "$TMP_BODY" -w '%{http_code}')

    if [[ -n "$cabecera_auth" ]]; then
        curl_args+=(-H "$cabecera_auth")
    fi

    if codigo="$(curl "${curl_args[@]}" "${BASE}${ruta}" 2>/dev/null)"; then
        if [[ "$codigo" == "000" || -z "$codigo" ]]; then
            HTTP_CODE=0
            HTTP_BODY=""
        else
            HTTP_CODE=$((10#$codigo))
            HTTP_BODY="$(cat "$TMP_BODY")"
        fi
    else
        HTTP_CODE=0
        HTTP_BODY=""
    fi
}

texto_resumen() {
    local json="$1"
    jq -r '"projectId=\(.projectId) totalTasks=\(.totalTasks) TODO=\(.byStatus.TODO) IN_PROGRESS=\(.byStatus.IN_PROGRESS) DONE=\(.byStatus.DONE) overdue=\(.overdue)"' <<<"$json"
}

detener_app() {
    if [[ -n "$APP_PID" && "$APP_DETENIDA" -eq 0 ]]; then
        APP_DETENIDA=1
        if kill -0 "$APP_PID" 2>/dev/null; then
            kill "$APP_PID" 2>/dev/null || true
            local intento=0
            while kill -0 "$APP_PID" 2>/dev/null && (( intento < 20 )); do
                sleep 0.5
                intento=$((intento + 1))
            done
            if kill -0 "$APP_PID" 2>/dev/null; then
                kill -9 "$APP_PID" 2>/dev/null || true
            fi
        fi
        wait "$APP_PID" 2>/dev/null || true
        echo "App detenida (PID ${APP_PID})."
    fi
}

limpiar() {
    detener_app
    rm -f "$TMP_BODY"
}
trap limpiar EXIT INT TERM

echo "Repositorio: ${RAIZ}"
echo "URL de la app: ${BASE}"

# 0. Si ya hay algo respondiendo en ese puerto, el script probaria esa app y no la tuya.
pedir '/info'
if [[ "$HTTP_CODE" -ne 0 ]]; then
    printf '%s[FALLA] Ya hay una app respondiendo en el puerto %s. Detenla (Ctrl+C en su terminal) y vuelve a correr el script.%s\n' "$ROJO" "$PUERTO" "$RESET"
    exit 1
fi

# 1. Empaquetar. Si no compila, no hay nada que arrancar.
echo "Empaquetando con Maven (mvn -q package -DskipTests), tarda unos segundos..."
mkdir -p "${RAIZ}/target"
(cd "$RAIZ" && mvn -q package -DskipTests) >"$LOG_BUILD" 2>&1
codigo_build=$?
if [[ "$codigo_build" -ne 0 ]]; then
    printf '%s[FALLA] mvn package no compilo (exit %s). Final de %s:%s\n' "$ROJO" "$codigo_build" "$LOG_BUILD" "$RESET"
    tail -n 20 "$LOG_BUILD"
    exit 1
fi

shopt -s nullglob
jars=("${RAIZ}/target"/taskflow-api-*.jar)
shopt -u nullglob
if [[ ${#jars[@]} -eq 0 ]]; then
    printf '%s[FALLA] No hay target/taskflow-api-*.jar tras empaquetar.%s\n' "$ROJO" "$RESET"
    exit 1
fi
JAR_NAME="$(basename "${jars[0]}")"

# 2. Arrancar en segundo plano. Un solo proceso java: se puede apagar sin dejar hijos vivos.
#    --server.address=127.0.0.1: la app escucha solo en esta maquina, no en la red.
#    java de JAVA_HOME si existe (el JDK 21 del curso); si no, el primero del PATH.
if [[ -n "${JAVA_HOME:-}" ]]; then
    JAVA_BIN="${JAVA_HOME}/bin/java"
else
    JAVA_BIN="$(command -v java)"
fi
if [[ -z "$JAVA_BIN" || ! -x "$JAVA_BIN" ]]; then
    printf '%s[FALLA] No se encontro el ejecutable java.%s\n' "$ROJO" "$RESET"
    exit 1
fi

(
    cd "$RAIZ" || exit 1
    exec "$JAVA_BIN" -jar "target/${JAR_NAME}" \
        --spring.profiles.active=h2 \
        "--server.port=${PUERTO}" \
        --server.address=127.0.0.1
) >"$LOG_APP" 2>"$LOG_ERR" &
APP_PID=$!
echo "App arrancando (PID ${APP_PID}). Esperando a que /info responda..."

# 3. Esperar a /info reintentando.
INICIO="$(date +%s)"
lista=0
while (( $(date +%s) - INICIO < ESPERA_MAX_SEG )); do
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        break
    fi
    pedir '/info'
    if [[ "$HTTP_CODE" -eq 200 ]]; then
        lista=1
        break
    fi
    sleep 2
done

if [[ "$lista" -eq 0 ]]; then
    if ! kill -0 "$APP_PID" 2>/dev/null; then
        wait "$APP_PID" 2>/dev/null
        exit_app=$?
        APP_DETENIDA=1
        motivo="se detuvo al arrancar (exit ${exit_app})"
    else
        motivo="no contesta /info tras ${ESPERA_MAX_SEG} s"
    fi
    printf '%s[FALLA] La app %s. Final de %s:%s\n' "$ROJO" "$motivo" "$LOG_APP" "$RESET"
    [[ -f "$LOG_APP" ]] && tail -n 20 "$LOG_APP"
    fallas=$((fallas + 1))
else
    echo "App lista en $(( $(date +%s) - INICIO )) s."

    # 4. Esperar a que termine la semilla. Spring Boot abre el puerto ANTES de correr DataSeeder
    #    (un CommandLineRunner): /info ya responde pero ana todavia no existe y el login da 401.
    #    Se reintenta el login y luego se espera a la ultima tarea que siembra (la 9).
    AUTH_HEADER=""
    while (( $(date +%s) - INICIO < ESPERA_MAX_SEG )); do
        if ! kill -0 "$APP_PID" 2>/dev/null; then
            break
        fi
        login_code="$(curl -sS --max-time 10 -X POST \
            -H 'Content-Type: application/json' \
            -d '{"username":"ana","password":"ana123"}' \
            -o "$TMP_BODY" -w '%{http_code}' \
            "${BASE}/auth/login" 2>/dev/null || echo '000')"
        if [[ "$login_code" == "200" ]]; then
            token="$(jq -r '.token // empty' "$TMP_BODY" 2>/dev/null || true)"
            if [[ -n "$token" ]]; then
                AUTH_HEADER="Authorization: Bearer ${token}"
                pedir '/tasks/9' "$AUTH_HEADER"
                if [[ "$HTTP_CODE" -eq 200 ]]; then
                    break
                fi
            fi
        fi
        AUTH_HEADER=""
        sleep 2
    done

    if [[ -z "$AUTH_HEADER" ]]; then
        printf '%s[FALLA] Error inesperado: La semilla no termino tras %s s (login de ana o GET /tasks/9 sin 200)%s\n' "$ROJO" "$ESPERA_MAX_SEG" "$RESET"
        fallas=$((fallas + 1))
    else
        pedir '/tasks/overdue' "$AUTH_HEADER"
        ids="$(jq -r 'if type == "array" then [.[] | .id] | map(tostring) | join(",") else "" end' <<<"$HTTP_BODY" 2>/dev/null || true)"
        informar 'GET /tasks/overdue devuelve solo la tarea 7' "HTTP ${HTTP_CODE} ids=${ids}" "HTTP 200 ids=${ESPERADO_OVERDUE}"

        pedir '/tasks/unassigned' "$AUTH_HEADER"
        ids="$(jq -r 'if type == "array" then [.[] | .id] | sort | map(tostring) | join(",") else "" end' <<<"$HTTP_BODY" 2>/dev/null || true)"
        informar 'GET /tasks/unassigned devuelve las tareas 4 y 6' "HTTP ${HTTP_CODE} ids=${ids}" "HTTP 200 ids=${ESPERADO_UNASSIGNED}"

        for id in 1 2 3; do
            pedir "/projects/${id}/summary" "$AUTH_HEADER"
            texto=""
            if [[ "$HTTP_CODE" -eq 200 ]]; then
                resumen="$(texto_resumen "$HTTP_BODY" 2>/dev/null || true)"
                nombre_recibido="$(jq -r '.projectName // empty' <<<"$HTTP_BODY" 2>/dev/null || true)"
                if [[ "$nombre_recibido" == "${NOMBRES[$id]}" ]]; then
                    nombre_ok='True'
                else
                    nombre_ok='False'
                fi
                texto="${resumen} projectNameOk=${nombre_ok}"
            fi
            informar "GET /projects/${id}/summary" "HTTP ${HTTP_CODE} ${texto}" "HTTP 200 ${ESPERADO_SUMMARY[$id]} projectNameOk=True"
        done

        pedir '/projects/99/summary' "$AUTH_HEADER"
        informar 'GET /projects/99/summary responde 404' "HTTP ${HTTP_CODE}" 'HTTP 404'

        pedir '/projects/1/summary'
        informar 'GET /projects/1/summary sin token responde 401' "HTTP ${HTTP_CODE}" 'HTTP 401'
        source "$(dirname "${BASH_SOURCE[0]}")/casos-assignee.sh"
    fi
fi

# 5. Apagar SIEMPRE antes de comprobar que el puerto ya no responde.
detener_app

pedir '/info'
informar "App apagada: el puerto ${PUERTO} ya no responde" "HTTP ${HTTP_CODE}" 'HTTP 0'

total=$((oks + fallas))
if [[ "$fallas" -eq 0 ]]; then
    printf '%sRESULTADO: %s/%s OK%s\n' "$VERDE" "$oks" "$total" "$RESET"
    exit 0
fi
printf '%sRESULTADO: %s de %s con FALLA. Logs de la app: %s%s\n' "$ROJO" "$fallas" "$total" "$LOG_APP" "$RESET"
exit 1
