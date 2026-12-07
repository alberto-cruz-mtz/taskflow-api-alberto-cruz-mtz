# Arquitectura de TaskFlow

TaskFlow es una API REST construida con Spring Boot. Su código principal vive bajo `com.taskflow` y separa el transporte HTTP, los casos de uso, el dominio y la persistencia. Los controladores intercambian DTOs con los clientes; las entidades JPA permanecen dentro de la aplicación.

## Capas y paquetes

- **`com.taskflow.controller`**: adaptadores HTTP. `TaskController` recibe las operaciones sobre tareas en `src/main/java/com/taskflow/controller/TaskController.java`; `ProjectController` maneja proyectos y sus tareas en `src/main/java/com/taskflow/controller/ProjectController.java`; `AuthController` expone registro e inicio de sesión en `src/main/java/com/taskflow/controller/AuthController.java`. Validan la forma de los cuerpos con `@Valid`, delegan el trabajo y construyen las respuestas HTTP.
- **`com.taskflow.dto`**: contratos de entrada y salida. Por ejemplo, `TaskRequest` y `TaskResponse` están en `src/main/java/com/taskflow/dto/TaskRequest.java` y `src/main/java/com/taskflow/dto/TaskResponse.java`. El cliente no envía el estado ni el proyecto al crear una tarea: el estado inicial se decide en el dominio y el proyecto se toma de la ruta.
- **`com.taskflow.service`**: casos de uso y coordinación. `TaskService` (`src/main/java/com/taskflow/service/TaskService.java`) y `ProjectService` (`src/main/java/com/taskflow/service/ProjectService.java`) coordinan dominio y repositorios; `AuthService` (`src/main/java/com/taskflow/service/AuthService.java`) implementa registro e inicio de sesión.
- **`com.taskflow.model`**: entidades y tipos del dominio. `Task` (`src/main/java/com/taskflow/model/Task.java`) y `Project` (`src/main/java/com/taskflow/model/Project.java`) representan entidades persistidas; `TaskStatus` (`src/main/java/com/taskflow/model/TaskStatus.java`), `Priority` (`src/main/java/com/taskflow/model/Priority.java`) y `User` (`src/main/java/com/taskflow/model/User.java`) contienen estados, prioridades y usuarios.
- **`com.taskflow.mapper`**: conversión manual entre DTOs y entidades. `TaskMapper` está en `src/main/java/com/taskflow/mapper/TaskMapper.java`; centraliza, entre otras conversiones, la creación de una tarea mediante la fábrica del dominio.
- **`com.taskflow.repository`**: contratos de acceso a datos de Spring Data JPA. `TaskRepository` está en `src/main/java/com/taskflow/repository/TaskRepository.java`; sus operaciones CRUD provienen de `JpaRepository` y sus consultas derivadas se construyen a partir del nombre de los métodos.
- **`com.taskflow.security`**: emisión y validación de tokens, carga de usuarios y reglas de acceso a proyectos. Sus componentes principales son `JwtService`, `JwtAuthenticationFilter` y `ProjectSecurity`, en `src/main/java/com/taskflow/security/JwtService.java`, `src/main/java/com/taskflow/security/JwtAuthenticationFilter.java` y `src/main/java/com/taskflow/security/ProjectSecurity.java`.
- **`com.taskflow.config`**: configuración transversal, incluida `SecurityConfig` (`src/main/java/com/taskflow/config/SecurityConfig.java`). `com.taskflow.advice` contiene `GlobalExceptionHandler` (`src/main/java/com/taskflow/advice/GlobalExceptionHandler.java`), que convierte excepciones conocidas en respuestas HTTP uniformes; `com.taskflow.exception` define las excepciones propias del dominio y la aplicación, como `ProjectNotFoundException` (`src/main/java/com/taskflow/exception/ProjectNotFoundException.java`), `TaskValidationException` (`src/main/java/com/taskflow/exception/TaskValidationException.java`) y `TaskStateException` (`src/main/java/com/taskflow/exception/TaskStateException.java`).

## Recorrido de `POST /projects/{projectId}/tasks`

1. **Seguridad de la solicitud.** Antes de llegar a Spring MVC, `SecurityConfig` aplica la cadena de filtros. `JwtAuthenticationFilter` busca `Authorization: Bearer <token>`; `JwtService` comprueba la firma y expiración, y el usuario se carga desde la base de datos. La ruta requiere autenticación.
2. **Validación y entrada HTTP.** `TaskController.createTask` recibe `projectId` de la ruta y un `TaskRequest` del JSON. `@Valid` aplica la validación de forma declarada en el DTO, como título no vacío y longitud de 3 a 120 caracteres, y prioridad obligatoria.
3. **Comprobación del proyecto.** El controlador consulta `ProjectService.buscarPorId(projectId)`. Si no existe, lanza `ProjectNotFoundException` y `GlobalExceptionHandler` responde 404. El ID del proyecto no se toma del JSON.
4. **Creación del dominio.** El controlador delega en `TaskService.crear`. Este usa `TaskMapper.aEntidadNueva`, que llama a `Task.crear`: la tarea nace con estado `TODO` e ID aún nulo. La fábrica aplica la regla de que la fecha límite, si se indicó, no puede estar en el pasado.
5. **Persistencia y respuesta.** `TaskService` pasa la entidad a `TaskRepository.save`; Spring Data JPA y Hibernate la insertan en la tabla de tareas y la base de datos asigna el ID. El controlador convierte el resultado a `TaskResponse` con `TaskMapper.aResponse` y responde 201, con `Location` apuntando a `/tasks/{id}`.

## Dónde viven las reglas de negocio

Las reglas que dependen del estado y los datos de una tarea viven principalmente en `Task`, junto a esos datos: la fábrica `Task.crear` valida la fecha al crear y fija `TODO`; el constructor valida las invariantes del título y la presencia de proyecto; `setStatus` impide pasar a `DONE` sin responsable; `estaVencida` calcula si una tarea está vencida. `TaskRequest` valida la forma de la petición en la frontera HTTP, mientras `TaskService` coordina operaciones y traduce la excepción de una transición de estado a `TaskStateException` (422). `TaskValidationException`, para errores de creación, se convierte en 400. La comprobación de existencia del proyecto para este POST la hace el controlador antes de crear la tarea.

## Seguridad con JWT

`SecurityConfig` configura una cadena sin sesión (`STATELESS`): las rutas de autenticación (`/auth/**`), la documentación, `/info`, la consola H2 y los recursos estáticos permitidos son públicos; el resto exige autenticación. `AuthService` verifica las credenciales de inicio de sesión con Spring Security y BCrypt, y `JwtService` emite un token firmado con el nombre de usuario y su expiración. El cliente lo envía en la cabecera `Authorization` en las solicitudes protegidas.

En cada solicitud, `JwtAuthenticationFilter` valida el token y carga el usuario y sus roles mediante `JpaUserDetailsService` (`src/main/java/com/taskflow/service/JpaUserDetailsService.java`); así se establece la autenticación para la autorización posterior. Un token inválido o expirado produce 401 desde el filtro; una solicitud protegida sin autenticación recibe 401 y un usuario autenticado sin permiso recibe 403. La regla específica de que solo el propietario o un administrador puede borrar un proyecto se aplica con `@PreAuthorize` en `ProjectController` y `ProjectSecurity`.

## Organización de los tests

Los tests están bajo `src/test/java/com/taskflow`, separados por alcance:

- **`unit`**: pruebas rápidas de dominio y servicios, sin iniciar Spring. Por ejemplo, `TaskServiceTest` (`src/test/java/com/taskflow/unit/TaskServiceTest.java`) usa Mockito para aislar el repositorio; `TaskValidationTest` (`src/test/java/com/taskflow/unit/TaskValidationTest.java`) cubre reglas de `Task`.
- **`slice`**: pruebas de una capa con el contexto reducido. `TaskControllerTest` (`src/test/java/com/taskflow/slice/TaskControllerTest.java`) usa `@WebMvcTest` y servicios simulados para comprobar HTTP, validación y respuestas; `TaskRepositoryTest` (`src/test/java/com/taskflow/slice/TaskRepositoryTest.java`) usa `@DataJpaTest` para consultas y persistencia.
- **`integration`**: pruebas con el contexto completo para validar interacciones entre seguridad, HTTP, servicios y JPA. `FlujoCompletoE2ETest` (`src/test/java/com/taskflow/integration/FlujoCompletoE2ETest.java`) recorre registro, login con JWT y creación de recursos; `SecurityRulesTest` (`src/test/java/com/taskflow/integration/SecurityRulesTest.java`) prueba las reglas de acceso.

`TaskRepositoryPostgresIT` (`src/test/java/com/taskflow/integration/TaskRepositoryPostgresIT.java`) es una prueba de integración con PostgreSQL mediante Testcontainers. El perfil `docker-it` del `pom.xml` la incluye al activar `-Ddocker.tests=true`; la ejecución normal de `mvn test` no activa esa prueba.
