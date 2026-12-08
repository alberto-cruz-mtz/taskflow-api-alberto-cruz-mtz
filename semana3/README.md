# Proyecto final · Semana 3 · GitHub Copilot

**Alumno:** `José Alberto Cruz Martínez` · **Usuario de GitHub:** `alberto-cruz-mtz`

## 1. Qué construí

| | Feature | Especificación |
|---|---|---|
| [x] | `PATCH /tasks/{id}/assignee` — cambiar el responsable | [`specs/assignee.md`](../specs/assignee.md) |

## 2. El pull request

- **URL del PR (mergeado):** `https://github.com/alberto-cruz-mtz/taskflow-api-alberto-cruz-mtz/pull/5`
- **Commit del merge en `main`:** `47114d6 Merge pull request #5 from alberto-cruz-mtz/feature/assignee`
- **Comentarios de Copilot code review:** `1`

## 3. Cómo lo hice

| Paso | Qué hice | Evidencia |
|---|---|---|
| Rama y spec | `git switch -c feature/assignee` y copié la spec a `specs/` | `git log --oneline main..feature/assignee` (antes del merge) |
| Implementación | `copilot -p "/crear-endpoint-taskflow …"` con `gpt-6-luna` | `semana3/sesion-implementacion.md` (tiene la línea `Skill "crear-endpoint-taskflow" loaded successfully`) |
| Revisión | agente `revisor` sobre `semana3/proyecto-final.diff` | `semana3/revision.md` (termina con `Veredicto:`) |
| Tests | `mvn test` en verde | `[INFO] Tests run: 84, Failures: 0, Errors: 0, Skipped: 0` |
| Comprobación REST | `verificar.sh` con `casos-assignee.sh` (migrados a Bash) | sección 5 de este documento |
| Code review | Copilot en el PR | la pestaña *Files changed* del PR |

## 4. Qué hizo el agente y qué corregí yo

| # | Qué hizo mal el agente (archivo) | Quién lo detectó | Cómo quedó corregido |
|---|---|---|---|
| 1 | Usó `any(Long.class)` en vez de `any()` al verificar que no se llama a `reasignar` con `assigneeId` nulo al enviar `{}` (`src/test/java/com/taskflow/slice/ReasignarTareaControllerTest.java`, línea 97) | Copilot code review | Cambio a mano en VS Code (`any(Long.class)` por `any()`), commit `23d9d57` |

**Lo que el agente hizo bien a la primera:** `TaskController.java`, `TaskService.java`, `TaskAssigneeUpdateRequest.java` y `ReasignarTareaServiceTest.java` cumplieron la especificación sin cambios en código de producción; los 84 tests y las 16 comprobaciones REST pasaron a la primera.

## 5. Comprobaciones REST

```text
Repositorio: /home/tito/taskflow-copilot-alberto-cruz-mtz
URL de la app: [http://127.0.0.1:8080](http://127.0.0.1:8080)
Empaquetando con Maven (mvn -q package -DskipTests), tarda unos segundos...
App arrancando (PID 199218). Esperando a que /info responda...
App lista en 4 s.
[OK]    GET /tasks/overdue devuelve solo la tarea 7
[OK]    GET /tasks/unassigned devuelve las tareas 4 y 6
[OK]    GET /projects/1/summary
[OK]    GET /projects/2/summary
[OK]    GET /projects/3/summary
[OK]    GET /projects/99/summary responde 404
[OK]    GET /projects/1/summary sin token responde 401
[OK]    PATCH /tasks/4/assignee asigna a luis
[OK]    GET /tasks/4 conserva el responsable nuevo
[OK]    PATCH /tasks/4/status a DONE ahora responde 200
[OK]    PATCH /tasks/2/assignee (DONE) responde 422
[OK]    PATCH /tasks/99/assignee responde 404
[OK]    PATCH /tasks/6/assignee con {} responde 400 y nombra assigneeId
[OK]    PATCH /tasks/6/assignee con 0 responde 400
[OK]    PATCH /tasks/6/assignee sin token responde 401
App detenida (PID 199218).
[OK]    App apagada: el puerto 8080 ya no responde
RESULTADO: 16/16 OK
```

## 6. Créditos de la semana

| Qué | AI credits |
|---|---|
| Usados en diciembre según github.com (incluye semanas anteriores si usaste Copilot antes) | `351` |
| Implementación con la skill (`AI Credits` del PF-2) | `1` |
| Revisión del `revisor` (`AI Credits` del PF-3) | `0.58` |
| Correcciones del PF-4 y del PF-6, si hubo (`AI Credits`) | `0` (PF-4 sin cambios y PF-6 corregido a mano) |