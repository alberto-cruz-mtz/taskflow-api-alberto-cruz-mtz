#!/usr/bin/env bash
# =============================================================================================
# casos-assignee.sh
#
# SINOPSIS
#   Casos REST de PATCH /tasks/{id}/assignee para el script del jueves, verificar.sh.
#   Migración a Bash de casos-assignee.ps1.
#
# DESCRIPCIÓN
#   Este archivo NO se ejecuta solo. verificar.sh lo carga con «source» (o «.») después de sus
#   propias comprobaciones, cuando la app ya está arrancada y ya hizo login. Por eso aquí se usan,
#   sin declararlas, cuatro cosas que define verificar.sh:
#     base      la URL de la app (http://127.0.0.1:<puerto>)
#     auth      la cabecera Authorization con el token de ana ("Authorization: Bearer <token>")
#     Pedir     GET que no falla en 4xx/5xx y deja el código en HTTP_CODIGO y el cuerpo en HTTP_CUERPO
#     Informar  imprime [OK] o [FALLA] y lleva la cuenta
#
#   Cómo se conecta (una sola línea en verificar.sh, justo debajo de la comprobación
#   «GET /projects/1/summary sin token responde 401»):
#       source "$(dirname "${BASH_SOURCE[0]}")/casos-assignee.sh"
#
#   Los pasos MODIFICAN datos y van en orden: el 3 depende del 1. Por eso se cargan al final de
#   verificar.sh, después de que las comprobaciones del jueves ya revisaron /tasks/unassigned con
#   la semilla intacta.
#   Valores esperados: specs/assignee.md, sección «Resultado esperado con la semilla».
# =============================================================================================

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo "Este archivo no se ejecuta solo. Cárgalo desde verificar.sh con:" >&2
    echo '  source "$(dirname "${BASH_SOURCE[0]}")/casos-assignee.sh"' >&2
    exit 1
fi

# Adaptador para conectar con verificar.sh
base="$BASE"
auth="$AUTH_HEADER"

Pedir() {
    pedir "$@"
    HTTP_CODIGO="$HTTP_CODE"
    HTTP_CUERPO="$HTTP_BODY"
}

Informar() {
    informar "$@"
}

# Extrae una propiedad de primer nivel de un objeto JSON (devuelve vacío si no existe o no es JSON).
_assignee_json_campo() {
    local json="$1"
    local campo="$2"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$json" | jq -r --arg k "$campo" \
            'if type == "object" and has($k) and .[$k] != null then .[$k] | tostring else "" end' 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c '
import json, sys
try:
    d = json.loads(sys.stdin.read())
    v = d.get(sys.argv[1]) if isinstance(d, dict) else None
    print("" if v is None else str(v), end="")
except Exception:
    pass
' "$campo"
    else
        echo "ERROR: se necesita jq o python3 para analizar respuestas JSON." >&2
        return 1
    fi
}

# Comprueba si el campo JSON "errors" contiene algún elemento que empiece por el prefijo dado
# (sin distinguir mayúsculas/minúsculas, como -like en PowerShell). Imprime True o False.
_assignee_errors_nombra_campo() {
    local json="$1"
    local prefijo="$2"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$json" | jq -r --arg p "$prefijo" '
            if type == "object" and (
                (.errors | if type == "array" then . elif type == "string" then [.] else [] end)
                | any(tostring | ascii_downcase | startswith($p | ascii_downcase))
            )
            then "True" else "False" end
        ' 2>/dev/null || printf 'False'
    elif command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c '
import json, sys
pref = sys.argv[1].lower()
try:
    d = json.loads(sys.stdin.read())
    errs = d.get("errors") if isinstance(d, dict) else None
    if isinstance(errs, str):
        errs = [errs]
    ok = isinstance(errs, list) and any(str(e).lower().startswith(pref) for e in errs)
    print("True" if ok else "False", end="")
except Exception:
    print("False", end="")
' "$prefijo"
    else
        echo "ERROR: se necesita jq o python3 para analizar respuestas JSON." >&2
        return 1
    fi
}

# PATCH con cuerpo JSON que, como Pedir, nunca falla por 4xx/5xx:
# deja el código HTTP en HTTP_CODIGO (0 si hay error de conexión) y el cuerpo en HTTP_CUERPO.
Parchear() {
    local ruta="$1"
    local json="$2"
    local cabecera="${3:-}"
    local tmp_cuerpo
    tmp_cuerpo="$(mktemp)"

    local -a args=(
        -sS
        -X PATCH
        --max-time 10
        -H 'Content-Type: application/json'
        -d "$json"
        -o "$tmp_cuerpo"
        -w '%{http_code}'
    )
    if [[ -n "$cabecera" ]]; then
        args+=(-H "$cabecera")
    fi

    local codigo
    if codigo="$(curl "${args[@]}" "${base}${ruta}" 2>&1)"; then
        HTTP_CODIGO="$((10#${codigo}))"
        HTTP_CUERPO="$(cat -- "$tmp_cuerpo")"
    else
        HTTP_CODIGO=0
        HTTP_CUERPO="$codigo"
    fi
    rm -f -- "$tmp_cuerpo"
}

# 1. La tarea 4 no tenía responsable: se le asigna luis (id 2).
Parchear '/tasks/4/assignee' '{"assigneeId": 2}' "$auth"
Informar 'PATCH /tasks/4/assignee asigna a luis' \
    "HTTP ${HTTP_CODIGO} assigneeId=$(_assignee_json_campo "$HTTP_CUERPO" 'assigneeId')" \
    'HTTP 200 assigneeId=2'

# 2. Se guardó en la base, no solo se respondió.
Pedir '/tasks/4' "$auth"
Informar 'GET /tasks/4 conserva el responsable nuevo' \
    "HTTP ${HTTP_CODIGO} assigneeId=$(_assignee_json_campo "$HTTP_CUERPO" 'assigneeId')" \
    'HTTP 200 assigneeId=2'

# 3. Con responsable, la regla de Task.setStatus ya deja pasar a DONE (antes del paso 1 era 422).
Parchear '/tasks/4/status' '{"status": "DONE"}' "$auth"
Informar 'PATCH /tasks/4/status a DONE ahora responde 200' \
    "HTTP ${HTTP_CODIGO} status=$(_assignee_json_campo "$HTTP_CUERPO" 'status')" \
    'HTTP 200 status=DONE'

# 4. Una tarea DONE no se reasigna: 422 con el mensaje de la spec (la 2 es DONE en la semilla).
Parchear '/tasks/2/assignee' '{"assigneeId": 3}' "$auth"
Informar 'PATCH /tasks/2/assignee (DONE) responde 422' \
    "HTTP ${HTTP_CODIGO} $(_assignee_json_campo "$HTTP_CUERPO" 'message')" \
    'HTTP 422 No se puede reasignar una tarea terminada.'

# 5. Tarea inexistente: 404.
Parchear '/tasks/99/assignee' '{"assigneeId": 2}' "$auth"
Informar 'PATCH /tasks/99/assignee responde 404' \
    "HTTP ${HTTP_CODIGO}" \
    'HTTP 404'

# 6 y 7. Cuerpo inválido: 400 por Bean Validation, con el campo nombrado en errors.
Parchear '/tasks/6/assignee' '{}' "$auth"
nombra_campo="$(_assignee_errors_nombra_campo "$HTTP_CUERPO" 'assigneeId')"
Informar 'PATCH /tasks/6/assignee con {} responde 400 y nombra assigneeId' \
    "HTTP ${HTTP_CODIGO} nombraCampo=${nombra_campo}" \
    'HTTP 400 nombraCampo=True'

Parchear '/tasks/6/assignee' '{"assigneeId": 0}' "$auth"
Informar 'PATCH /tasks/6/assignee con 0 responde 400' \
    "HTTP ${HTTP_CODIGO}" \
    'HTTP 400'

# 8. Sin token: 401.
Parchear '/tasks/6/assignee' '{"assigneeId": 2}'
Informar 'PATCH /tasks/6/assignee sin token responde 401' \
    "HTTP ${HTTP_CODIGO}" \
    'HTTP 401'
