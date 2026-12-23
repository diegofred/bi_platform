# BI Platform --- Plan maestro de arquitectura e implementación

**Versión:** 1.0\
**Fecha:** 22 de diciembre de 2026\
**Estado:** Propuesta base para iniciar el proyecto\
**Idioma:** Español\
**Stack principal:** Ruby on Rails + PostgreSQL

------------------------------------------------------------------------

## 1. Resumen ejecutivo

El objetivo es construir una plataforma de Business Intelligence (BI)
self-service, inspirada funcionalmente en Power BI y Metabase,
utilizando Ruby on Rails como núcleo.

La plataforma permitirá que organizaciones conecten múltiples fuentes de
datos, ingieran y normalicen información, definan datasets, dimensiones
y métricas, construyan reportes visuales y compongan dashboards
interactivos.

Habrá dos perfiles principales:

-   **Usuarios de negocio:** crear reportes y dashboards mediante una
    interfaz visual, sin escribir SQL.
-   **Usuarios técnicos y analistas:** administrar fuentes, modelar
    datos, definir métricas avanzadas y, cuando tengan permiso, ejecutar
    consultas SQL controladas.

La solución se construirá inicialmente como un **monolito modular
multi-tenant**, evitando microservicios prematuros. La metadata y las
configuraciones vivirán en la base de datos de la aplicación. Los datos
analíticos se consolidarán en PostgreSQL para simplificar las consultas
entre fuentes heterogéneas.

### 1.1 Objetivos

1.  Conectar fuentes heterogéneas: PostgreSQL, MySQL, APIs REST y
    archivos CSV/XLSX.
2.  Descubrir esquemas y permitir seleccionar qué datos importar.
3.  Ejecutar ingestas manuales y programadas.
4.  Normalizar y materializar datos en una capa analítica central.
5.  Definir datasets, dimensiones, métricas y relaciones.
6.  Construir consultas mediante una interfaz visual.
7.  Crear reportes con gráficos y tablas.
8.  Crear dashboards compuestos por widgets reutilizables.
9.  Aplicar aislamiento y permisos por organización.
10. Permitir exportar resultados y dashboards en formatos útiles.

### 1.2 No objetivos del MVP

No intentar construir inicialmente:

-   Un reemplazo completo de Power BI.
-   Streaming o analítica en tiempo real.
-   Un motor OLAP distribuido.
-   Un lenguaje de modelado complejo comparable con DAX.
-   Predicción, machine learning o analítica avanzada.
-   Alertas sofisticadas y suscripciones programadas.
-   Un marketplace público de conectores.
-   Colaboración simultánea en dashboards.
-   Una capa de federación que ejecute joins distribuidos entre fuentes.
-   Un sistema de permisos de granularidad arbitraria por celda.

Estas capacidades podrán incorporarse cuando exista una necesidad
validada.

------------------------------------------------------------------------

## 2. Principios arquitectónicos

1.  **Modular monolith:** un solo deploy y una sola aplicación Rails,
    con límites explícitos entre dominios.
2.  **Multi-tenancy desde el inicio:** toda entidad de negocio pertenece
    a una organización.
3.  **Metadata-driven:** datasets, métricas, reportes y dashboards se
    definen mediante registros y configuraciones versionables.
4.  **Separación entre ingesta y consulta:** el pipeline de ingesta no
    forma parte del Query Engine.
5.  **Consolidación analítica:** los reportes consultan datos preparados
    en el almacén analítico, no APIs externas en cada render.
6.  **Adapters para fuentes:** los conectores comparten contratos y se
    pueden extender sin modificar el motor de consultas.
7.  **SQL seguro:** el frontend nunca envía SQL arbitrario para
    ejecución directa.
8.  **Observabilidad:** cada sincronización y consulta debe poder
    rastrearse.
9.  **Reproducibilidad:** conservar versiones de definiciones y
    metadatos relevantes.
10. **Escalabilidad progresiva:** comenzar con PostgreSQL; evaluar otro
    motor solo con métricas que justifiquen el cambio.

------------------------------------------------------------------------

## 3. Stack tecnológico

Las versiones concretas deben fijarse al crear el repositorio y
mantenerse mediante el lockfile. No actualizar dependencias mayores
automáticamente durante el desarrollo del MVP.

  -----------------------------------------------------------------------
  Área                    Tecnología propuesta    Responsabilidad
  ----------------------- ----------------------- -----------------------
  Backend                 Ruby on Rails 8.x       Aplicación, API,
                                                  dominio y
                                                  administración

  Lenguaje                Ruby 3.3+               Lógica de negocio

  Base de datos           PostgreSQL              Metadata y
                                                  almacenamiento
                                                  analítico inicial

  Frontend                Rails Views + Hotwire   Navegación e
                                                  interactividad

  Interacciones           Stimulus                Comportamiento de
                                                  componentes

  CSS                     Tailwind CSS            Sistema visual

  Gráficos                Apache ECharts          Visualizaciones
                                                  interactivas

  Background jobs         Sidekiq                 Ingesta, sincronización
                                                  y exportaciones

  Cola/cache              Redis                   Jobs y caché

  Autenticación           Devise o autenticación  Sesiones y usuarios
                          Rails equivalente       

  Autorización            Pundit                  Políticas por recurso

  Testing                 RSpec + FactoryBot      Pruebas automatizadas

  Browser testing         Capybara + Playwright,  Flujos end-to-end
                          si se necesita          

  Contenedores            Docker / Docker Compose Entorno reproducible

  CI                      GitHub Actions o        Lint, tests y seguridad
                          equivalente             

  Errores                 Plataforma de error     Excepciones y fallos
                          tracking                operativos
  -----------------------------------------------------------------------

### 3.1 Decisiones de frontend

No incorporar React en el primer MVP. Hotwire y Stimulus deberían cubrir
formularios, filtros, navegación, actualizaciones parciales y
configuración de reportes.

ECharts será responsable de los gráficos. Se creará una capa propia que
traduzca el resultado normalizado del Query Engine a opciones de
ECharts. Así, la lógica de visualización no queda acoplada a las
consultas SQL.

### 3.2 Dependencias adicionales

Evaluar, sin incorporar todas automáticamente:

-   `pg` para conexiones PostgreSQL.
-   `mysql2` para conexiones MySQL.
-   `roo` o alternativa mantenida para XLSX.
-   `csv` de Ruby para CSV.
-   `connection_pool` si se necesita administrar pools externos.
-   `rack-attack` para rate limiting.
-   `strong_migrations` para cambios seguros de esquema.
-   `annotate` solo si aporta valor al equipo.
-   `brakeman` y `bundler-audit` para controles de seguridad.

Cada dependencia debe justificarse y revisarse por mantenimiento,
licencia y compatibilidad.

------------------------------------------------------------------------

## 4. Arquitectura de alto nivel

``` mermaid
flowchart TB
  U[Business Users / Analysts / Developers] --> UI[Rails UI - Hotwire - Stimulus]
  UI --> APP[Rails Modular Monolith]
  APP --> AUTH[Authentication / Authorization / Tenant Context]
  APP --> META[(Metadata PostgreSQL)]
  APP --> QE[Query Engine]
  APP --> ING[Ingestion Orchestrator]
  APP --> REP[Reports and Dashboards]
  ING --> JOBS[Sidekiq / Redis]
  JOBS --> CONN[Source Connector Adapters]
  CONN --> PG[External PostgreSQL]
  CONN --> MY[External MySQL]
  CONN --> API[REST APIs]
  CONN --> FILES[CSV / XLSX]
  CONN --> STAGE[Raw / Staging / Analytics Storage]
  STAGE --> QE
  QE --> CACHE[Query Cache]
  CACHE --> UI
  REP --> UI
```

### 4.1 Componentes

-   **Presentation:** páginas, formularios, visual query builder,
    reportes y dashboards.
-   **Application:** casos de uso, coordinación, validación y
    autorización.
-   **Domain:** reglas de datasets, métricas, relaciones, reportes y
    dashboards.
-   **Connectors:** adaptadores para descubrir, extraer y sincronizar
    fuentes.
-   **Ingestion:** pipeline de extracción, staging, validación y
    materialización.
-   **Query Engine:** valida la definición de consulta, construye SQL
    parametrizado y normaliza resultados.
-   **Storage:** metadata, staging y datos analíticos.
-   **Background processing:** tareas largas y programadas.
-   **Observability:** logs estructurados, métricas, trazabilidad y
    alertas operativas.

### 4.2 Monolito modular

Mantener una sola aplicación Rails. Los módulos deben comunicarse
mediante interfaces de servicios y objetos de dominio definidos, no
mediante dependencias circulares entre modelos.

No extraer microservicios hasta que una necesidad concreta de
escalabilidad, aislamiento operativo o despliegue independiente lo
justifique.

------------------------------------------------------------------------

## 5. Estrategia de almacenamiento de datos

### 5.1 Enfoque recomendado

Para el MVP, consolidar los datos en PostgreSQL. No ejecutar consultas
de dashboards directamente contra múltiples APIs o bases externas.

La arquitectura tendrá tres capas lógicas:

1.  **Raw:** conserva la información extraída, con referencia a la
    fuente y al lote de ingesta.
2.  **Staging:** normaliza tipos, nombres, fechas y valida registros.
3.  **Analytics:** contiene tablas preparadas y tipadas que consultan
    los datasets y reportes.

``` mermaid
flowchart LR
  SRC[External Sources] --> RAW[Raw Layer]
  RAW --> STG[Staging Layer]
  STG --> ANA[Analytics Layer]
  ANA --> SEM[Semantic Layer]
  SEM --> Q[Query Engine]
  Q --> R[Reports]
  R --> D[Dashboards]
```

### 5.2 Reglas

-   No almacenar todos los registros de negocio en una única columna
    JSONB como modelo analítico definitivo.
-   Utilizar tablas y columnas tipadas para datos que se consultan y
    agregan.
-   JSONB es apropiado para configuraciones, metadata flexible, payloads
    originales y opciones de visualización.
-   Cada registro importado debe poder relacionarse con su fuente y lote
    de ingesta.
-   Definir estrategia de deduplicación e idempotencia por conector.
-   Mantener timestamps de extracción, carga y actualización.
-   Registrar errores por lote y, cuando sea viable, por registro.
-   No sobrescribir datos válidos con una ingesta parcial fallida.
-   Definir políticas de retención y eliminación por organización.

### 5.3 Estrategias de sincronización

  -----------------------------------------------------------------------
  Fuente                  MVP                     Evolución
  ----------------------- ----------------------- -----------------------
  PostgreSQL              Full e incremental      CDC si se justifica

  MySQL                   Full e incremental      CDC si se justifica

  REST API                Paginación y            Webhooks e incremental
                          cursor/updated_at       avanzado

  CSV                     Importación manual      Importaciones
                                                  programadas

  XLSX                    Importación manual      Plantillas y validación
                                                  avanzada

  Webhooks                Fuera del alcance       Event ingestion
                          inicial                 
  -----------------------------------------------------------------------

La sincronización incremental requiere una columna confiable de
actualización, cursor o mecanismo equivalente. Si la fuente no ofrece
uno, usar full refresh o una estrategia documentada de comparación.

------------------------------------------------------------------------

## 6. Multi-tenancy, identidad y permisos

### 6.1 Modelo

Una organización es el límite de aislamiento de los datos de la
plataforma.

Entidades como `DataSource`, `Dataset`, `Report` y `Dashboard` deben
tener `organization_id`.

### 6.2 Roles iniciales

  Rol       Capacidades
  --------- --------------------------------------------
  Owner     Control total de la organización
  Admin     Gestiona usuarios, fuentes y recursos
  Analyst   Modela datos y crea reportes
  Viewer    Consulta dashboards y reportes compartidos

Los permisos deben implementarse en el backend mediante políticas.
Ocultar botones en la UI no constituye autorización.

### 6.3 Requisitos obligatorios

-   Resolver el tenant desde la sesión y membresía autorizada; nunca
    confiar en un `organization_id` enviado por el navegador.
-   Aplicar scope de organización en cada operación.
-   Verificar ownership de relaciones y recursos asociados.
-   Evitar que un reporte de una organización referencie un dataset de
    otra.
-   Agregar pruebas negativas de acceso cruzado.
-   Considerar claves foráneas compuestas o constraints que refuercen el
    ownership cuando corresponda.
-   Evaluar PostgreSQL Row-Level Security como defensa adicional, no
    como sustituto de las políticas de aplicación.
-   Los jobs deben recibir un identificador de organización explícito y
    volver a validar el acceso al recurso.

------------------------------------------------------------------------

## 7. Modelo de dominio y base de datos

El siguiente modelo es una base conceptual. Los nombres y tipos finales
deben ajustarse durante las migraciones.

### 7.1 Organizaciones y usuarios

#### `organizations`

-   `id`
-   `name`
-   `slug`
-   `settings` JSONB
-   `created_at`
-   `updated_at`

#### `users`

-   `id`
-   `email`
-   `encrypted_password` si se usa Devise
-   campos de autenticación
-   `created_at`
-   `updated_at`

#### `memberships`

-   `id`
-   `organization_id`
-   `user_id`
-   `role`
-   `status`
-   timestamps

Índice único recomendado: `(organization_id, user_id)`.

Una tabla `memberships` es preferible a guardar un único
`organization_id` en `users` si un usuario puede pertenecer a más de una
organización.

### 7.2 Fuentes de datos

#### `data_sources`

-   `id`
-   `organization_id`
-   `name`
-   `adapter_type`
-   `configuration` JSONB
-   `credentials_ciphertext` o referencia a un secret manager
-   `status`
-   `last_tested_at`
-   `last_synced_at`
-   `created_at`
-   `updated_at`

No guardar passwords, tokens o API keys en JSONB sin cifrado. Separar
configuración no sensible de secretos.

#### `data_tables`

-   `id`
-   `organization_id`
-   `data_source_id`
-   `schema_name`
-   `table_name`
-   `display_name`
-   `columns_metadata` JSONB
-   `primary_key_metadata` JSONB
-   `sync_strategy`
-   `sync_configuration` JSONB
-   `selected_for_ingestion`
-   timestamps

#### `sync_jobs`

-   `id`
-   `organization_id`
-   `data_source_id`
-   `status`
-   `started_at`
-   `completed_at`
-   `records_read`
-   `records_written`
-   `records_rejected`
-   `error_summary`
-   `metadata` JSONB
-   timestamps

#### `ingestion_batches`

-   `id`
-   `organization_id`
-   `data_source_id`
-   `data_table_id`
-   `sync_job_id`
-   `status`
-   `started_at`
-   `completed_at`
-   `source_cursor`
-   `records_read`
-   `records_written`
-   `records_rejected`
-   `checksum`
-   `error_details` JSONB
-   timestamps

### 7.3 Datasets y semantic layer

#### `datasets`

-   `id`
-   `organization_id`
-   `name`
-   `slug`
-   `description`
-   `definition` JSONB
-   `materialization_strategy`
-   `refresh_interval`
-   `status`
-   `current_version`
-   timestamps

#### `dataset_versions`

-   `id`
-   `organization_id`
-   `dataset_id`
-   `version`
-   `definition_snapshot` JSONB
-   `schema_snapshot` JSONB
-   `created_by_id`
-   timestamps

#### `dimensions`

-   `id`
-   `organization_id`
-   `dataset_id`
-   `name`
-   `field_name`
-   `data_type`
-   `description`
-   `display_format`
-   `default_aggregation`
-   `is_filterable`
-   `is_groupable`
-   `position`
-   timestamps

#### `metrics`

-   `id`
-   `organization_id`
-   `dataset_id`
-   `name`
-   `field_name`
-   `aggregation`
-   `expression`
-   `data_type`
-   `format`
-   `description`
-   `is_active`
-   timestamps

Las expresiones deben pertenecer a un lenguaje controlado o a SQL
validado por usuarios autorizados. No ejecutar strings arbitrarios de
usuarios de negocio.

#### `dataset_relationships`

-   `id`
-   `organization_id`
-   `dataset_id`
-   `related_dataset_id`
-   `relationship_type`
-   `source_key`
-   `target_key`
-   `cardinality`
-   `status`
-   timestamps

Las relaciones deben validarse para evitar joins ambiguos, explosión de
filas y relaciones entre tenants.

### 7.4 Reportes y dashboards

#### `reports`

-   `id`
-   `organization_id`
-   `dataset_id`
-   `name`
-   `description`
-   `query_definition` JSONB
-   `visualization_type`
-   `visualization_options` JSONB
-   `status`
-   `created_by_id`
-   `updated_by_id`
-   timestamps

#### `dashboards`

-   `id`
-   `organization_id`
-   `name`
-   `description`
-   `layout` JSONB
-   `filters_configuration` JSONB
-   `visibility`
-   `created_by_id`
-   `updated_by_id`
-   timestamps

#### `dashboard_widgets`

-   `id`
-   `organization_id`
-   `dashboard_id`
-   `report_id`
-   `position`
-   `width`
-   `height`
-   `visualization_overrides` JSONB
-   timestamps

#### `dashboard_shares` (fase posterior)

-   `id`
-   `organization_id`
-   `dashboard_id`
-   `share_token_digest`
-   `expires_at`
-   `created_by_id`
-   timestamps

Los links públicos o compartidos requieren políticas específicas,
expiración, revocación y controles contra filtración de datos.

### 7.5 Consultas, caché y auditoría

#### `query_executions`

-   `id`
-   `organization_id`
-   `user_id`
-   `dataset_id`
-   `report_id`, nullable
-   `status`
-   `started_at`
-   `completed_at`
-   `duration_ms`
-   `rows_returned`
-   `cache_hit`
-   `error_code`
-   `metadata` JSONB

No guardar credenciales ni datos sensibles de resultados en logs.

#### `audit_events`

-   `id`
-   `organization_id`
-   `user_id`
-   `action`
-   `resource_type`
-   `resource_id`
-   `metadata` JSONB
-   `created_at`

Auditar cambios en fuentes, credenciales, datasets, métricas, permisos y
dashboards.

### 7.6 Diagrama de relaciones

``` mermaid
erDiagram
  ORGANIZATION ||--o{ MEMBERSHIP : has
  USER ||--o{ MEMBERSHIP : joins
  ORGANIZATION ||--o{ DATA_SOURCE : owns
  DATA_SOURCE ||--o{ DATA_TABLE : exposes
  DATA_SOURCE ||--o{ SYNC_JOB : runs
  SYNC_JOB ||--o{ INGESTION_BATCH : contains
  ORGANIZATION ||--o{ DATASET : owns
  DATASET ||--o{ DATASET_VERSION : versions
  DATASET ||--o{ DIMENSION : defines
  DATASET ||--o{ METRIC : defines
  DATASET ||--o{ DATASET_RELATIONSHIP : relates
  ORGANIZATION ||--o{ REPORT : owns
  DATASET ||--o{ REPORT : powers
  ORGANIZATION ||--o{ DASHBOARD : owns
  DASHBOARD ||--o{ DASHBOARD_WIDGET : contains
  REPORT ||--o{ DASHBOARD_WIDGET : renders
  ORGANIZATION ||--o{ QUERY_EXECUTION : records
  ORGANIZATION ||--o{ AUDIT_EVENT : records
```

------------------------------------------------------------------------

## 8. Contrato de conectores

Todos los conectores deben implementar una interfaz común. La interfaz
no debe asumir que todas las fuentes soportan las mismas capacidades.

### 8.1 Operaciones

-   `test_connection`
-   `discover_schema`
-   `list_tables`
-   `describe_table`
-   `extract`
-   `capabilities`

### 8.2 Contrato conceptual Ruby

``` ruby
module Connectors
  class Base
    def test_connection
      raise NotImplementedError
    end

    def discover_schema
      raise NotImplementedError
    end

    def list_tables
      raise NotImplementedError
    end

    def describe_table(table_name)
      raise NotImplementedError
    end

    def extract(table:, cursor: nil, limit: nil)
      raise NotImplementedError
    end

    def capabilities
      {
        incremental_sync: false,
        schema_discovery: false,
        pagination: false,
        read_only: true
      }
    end
  end
end
```

### 8.3 Conectores del MVP

1.  PostgreSQL.
2.  MySQL.
3.  REST API genérico con configuración de autenticación y paginación.
4.  CSV.
5.  XLSX.

### 8.4 Requisitos de seguridad de conectores

-   Preferir usuarios de base de datos read-only.
-   Nunca permitir que una fuente externa ejecute operaciones de
    escritura desde el BI.
-   Usar TLS cuando esté disponible.
-   Validar hosts, puertos y destinos para evitar SSRF.
-   Bloquear loopback, link-local y rangos privados salvo que el
    administrador configure explícitamente una red permitida.
-   Evitar acceso a metadata services de cloud.
-   Limitar timeouts, tamaño de respuesta, filas y concurrencia.
-   No registrar tokens ni connection strings.
-   Cifrar secretos en reposo.
-   Rotar credenciales y permitir desconectar/revocar fuentes.
-   Validar certificados TLS; no desactivar la verificación.
-   Restringir red de salida del proceso de conectores cuando sea
    posible.

------------------------------------------------------------------------

## 9. Pipeline de ingesta

### 9.1 Flujo

1.  El usuario registra una fuente.
2.  El conector valida la conexión.
3.  Se descubre el esquema.
4.  El usuario selecciona tablas o endpoints.
5.  Se configura full refresh o incremental.
6.  Se crea un `SyncJob`.
7.  Sidekiq ejecuta la extracción.
8.  Los datos se guardan en raw/staging.
9.  Se validan y normalizan.
10. Se materializan en analytics.
11. Se actualiza el estado y la metadata.
12. Se invalida la caché afectada.
13. Se notifica el resultado.

### 9.2 Propiedades necesarias

-   Idempotencia.
-   Reintentos con backoff.
-   Locks para evitar sincronizaciones simultáneas incompatibles.
-   Checkpoints/cursors.
-   Manejo de rate limits.
-   Paginación.
-   Límites de memoria y tamaño.
-   Dead-letter o estado terminal para fallos repetidos.
-   Cancelación segura.
-   Métricas de filas leídas, escritas y rechazadas.
-   Registro de errores sin exponer secretos.
-   Atomicidad o estrategia de swap para publicar datos solo cuando el
    lote esté validado.

### 9.3 Jobs iniciales

-   `TestDataSourceConnectionJob`
-   `DiscoverDataSourceSchemaJob`
-   `SyncDataSourceJob`
-   `IngestDataTableJob`
-   `NormalizeIngestionBatchJob`
-   `MaterializeDatasetJob`
-   `RefreshDatasetJob`
-   `ExportReportJob`

------------------------------------------------------------------------

## 10. Semantic Layer

La semantic layer permite que el usuario trabaje con conceptos de
negocio en lugar de nombres físicos de tablas y columnas.

### 10.1 Dataset de ejemplo

Dataset: `Sales`

Dimensiones:

-   `customer`
-   `region`
-   `transaction_date`
-   `product`
-   `status`

Métricas:

-   `total_revenue`: suma de `amount`.
-   `transaction_count`: conteo de transacciones.
-   `average_order`: promedio de `amount`.

### 10.2 Responsabilidades

-   Definir nombres de negocio.
-   Definir tipos de datos y formatos.
-   Definir agregaciones permitidas.
-   Definir relaciones y cardinalidades.
-   Validar campos disponibles.
-   Resolver métricas y dimensiones.
-   Versionar definiciones.
-   Detectar cambios incompatibles de esquema.

### 10.3 Expresiones

Para el MVP, soportar agregaciones controladas:

-   `SUM`
-   `COUNT`
-   `COUNT_DISTINCT`
-   `AVG`
-   `MIN`
-   `MAX`

Las métricas calculadas deben implementarse mediante expresiones
validadas o una DSL acotada. No permitir interpolación de texto SQL sin
validación.

------------------------------------------------------------------------

## 11. Query Engine

El Query Engine es el núcleo de la plataforma. Recibe una definición
estructurada, la valida, resuelve metadata y construye SQL
parametrizado.

### 11.1 Flujo

``` mermaid
flowchart TD
  A[Query Definition] --> B[Authorization]
  B --> C[Dataset Resolver]
  C --> D[Schema and Field Validator]
  D --> E[Metric and Dimension Resolver]
  E --> F[Relationship Resolver]
  F --> G[Filter Validator]
  G --> H[Parameterized SQL Builder]
  H --> I[Query Limits]
  I --> J[Execution]
  J --> K[Result Formatter]
  K --> L[Cache]
  L --> M[Report / Dashboard]
```

### 11.2 Ejemplo de definición

``` json
{
  "dataset": "sales",
  "dimensions": ["region", "month"],
  "metrics": ["total_revenue"],
  "filters": [
    {
      "field": "status",
      "operator": "equals",
      "value": "completed"
    }
  ],
  "sort": [
    {
      "field": "total_revenue",
      "direction": "desc"
    }
  ],
  "limit": 100
}
```

### 11.3 Operadores permitidos

-   `equals`
-   `not_equals`
-   `greater_than`
-   `greater_than_or_equal`
-   `less_than`
-   `less_than_or_equal`
-   `between`
-   `in`
-   `not_in`
-   `contains` para strings, con escape adecuado
-   `is_null`
-   `is_not_null`

No aceptar nombres de tablas, columnas, funciones u operadores
arbitrarios enviados por el cliente. Resolverlos contra metadata
autorizada y utilizar allowlists.

### 11.4 Seguridad y límites

-   Parametrizar valores.
-   Validar identificadores contra metadata.
-   Aplicar tenant scope en el backend.
-   Aplicar permisos de dataset y campos.
-   Establecer timeout de consulta.
-   Limitar filas devueltas.
-   Limitar profundidad y cantidad de joins.
-   Limitar tamaño de filtros y payloads.
-   Cancelar consultas que superen los límites.
-   Evitar `SELECT *`.
-   No permitir DDL/DML en el Query Engine de reportes.
-   Usar conexión read-only para SQL Editor.
-   Auditar consultas técnicas.
-   No mostrar mensajes SQL internos o credenciales a usuarios finales.

### 11.5 SQL Editor

El SQL Editor no es requisito para usuarios de negocio. Puede ofrecerse
a analistas y desarrolladores con permisos específicos.

Controles mínimos:

-   Conexión read-only.
-   Una sentencia por ejecución.
-   Rechazar operaciones de escritura y comandos administrativos.
-   Timeout y límite de filas.
-   Control de acceso por fuente/dataset.
-   Auditoría.
-   Restricciones de red.
-   No confiar únicamente en un regex para determinar si SQL es seguro;
    usar un parser/estrategia de validación adecuada y permisos
    read-only en la base.

------------------------------------------------------------------------

## 12. Report Builder

### 12.1 Experiencia de negocio

El usuario podrá:

1.  Seleccionar un dataset.
2.  Elegir dimensiones.
3.  Elegir métricas.
4.  Agregar filtros.
5.  Elegir orden y límite.
6.  Seleccionar visualización.
7.  Configurar títulos, formatos y leyendas.
8.  Ejecutar una vista previa.
9.  Guardar el reporte.

### 12.2 Visualizaciones iniciales

-   KPI / single value.
-   Tabla.
-   Bar chart.
-   Line chart.
-   Pie / donut.
-   Area chart.

No implementar todos los tipos de gráficos de ECharts en el MVP.

### 12.3 Estructura de reporte

Un reporte debe guardar:

-   Dataset y versión.
-   Query definition.
-   Tipo de visualización.
-   Opciones visuales.
-   Propietario y timestamps.
-   Estado y permisos.

El reporte debe poder ejecutarse independientemente del dashboard.

------------------------------------------------------------------------

## 13. Dashboard Builder

### 13.1 Funcionalidades

-   Crear dashboard.
-   Agregar reportes existentes como widgets.
-   Reordenar widgets.
-   Redimensionar widgets.
-   Configurar layout.
-   Definir filtros globales.
-   Guardar cambios.
-   Visualizar en modo lectura.

### 13.2 Layout

Guardar la posición y tamaño de widgets en JSONB, validando el esquema
en el backend.

Ejemplo conceptual:

``` json
{
  "columns": 12,
  "widgets": [
    {
      "id": "widget-1",
      "x": 0,
      "y": 0,
      "width": 6,
      "height": 3
    },
    {
      "id": "widget-2",
      "x": 6,
      "y": 0,
      "width": 6,
      "height": 3
    }
  ]
}
```

La identidad del widget debe corresponder a un registro real; no confiar
en IDs arbitrarios para autorizar recursos.

### 13.3 Filtros globales

Los filtros del dashboard podrán aplicarse a widgets compatibles. Para
ello, definir un contrato explícito de mapeo entre el campo del filtro
global y las dimensiones de cada dataset.

No asumir que dos campos con el mismo nombre representan la misma
dimensión.

------------------------------------------------------------------------

## 14. Caché y rendimiento

### 14.1 Estrategia

-   Caché de resultados del Query Engine.
-   Caché de metadata de esquemas.
-   Caché de definiciones de datasets.
-   Invalidación cuando se actualiza un dataset o una fuente.
-   TTL configurable según tipo de consulta.
-   Evitar caché compartida entre organizaciones.

### 14.2 Clave de caché

La clave debe incluir como mínimo:

-   Organización.
-   Dataset y versión.
-   Definición normalizada de consulta.
-   Contexto de permisos relevante.
-   Versión de datos/materialización.
-   Parámetros que alteren el resultado.

No cachear resultados sensibles en una clave que pueda colisionar entre
usuarios o tenants con permisos diferentes.

### 14.3 Optimización posterior

-   Índices en tablas analíticas.
-   Materialized views.
-   Pre-aggregations.
-   Particionamiento.
-   Connection pooling.
-   Motor analítico especializado si el volumen lo exige.

No introducir ClickHouse, Snowflake o BigQuery antes de medir volumen,
latencia y costos con cargas reales.

------------------------------------------------------------------------

## 15. API y rutas iniciales

La UI puede consumir endpoints Rails JSON internos. Mantener contratos
consistentes aunque no se publique una API externa en el MVP.

### 15.1 Recursos

``` text
POST   /data_sources
GET    /data_sources
GET    /data_sources/:id
PATCH  /data_sources/:id
DELETE /data_sources/:id

POST   /data_sources/:id/test_connection
POST   /data_sources/:id/discover_schema
POST   /data_sources/:id/sync
GET    /data_sources/:id/sync_jobs

GET    /datasets
POST   /datasets
GET    /datasets/:id
PATCH  /datasets/:id
DELETE /datasets/:id

POST   /datasets/:id/preview
POST   /datasets/:id/validate

GET    /reports
POST   /reports
GET    /reports/:id
PATCH  /reports/:id
DELETE /reports/:id
POST   /reports/:id/run
POST   /reports/:id/export

GET    /dashboards
POST   /dashboards
GET    /dashboards/:id
PATCH  /dashboards/:id
DELETE /dashboards/:id
POST   /dashboards/:id/duplicate
```

### 15.2 Convenciones

-   Autorización en cada endpoint.
-   Validación fuerte de parámetros.
-   Respuestas JSON consistentes.
-   Errores con código estable y mensaje seguro.
-   Paginación para listados.
-   Límites de payload.
-   Idempotency keys para operaciones de ingesta cuando corresponda.
-   No exponer secretos en respuestas.
-   Versionar API pública cuando exista.

------------------------------------------------------------------------

## 16. Estructura inicial de Rails

``` text
app/
  controllers/
    data_sources/
    datasets/
    reports/
    dashboards/

  models/
    organization.rb
    user.rb
    membership.rb
    data_source.rb
    data_table.rb
    sync_job.rb
    ingestion_batch.rb
    dataset.rb
    dataset_version.rb
    dimension.rb
    metric.rb
    dataset_relationship.rb
    report.rb
    dashboard.rb
    dashboard_widget.rb
    query_execution.rb
    audit_event.rb

  policies/
    data_source_policy.rb
    dataset_policy.rb
    report_policy.rb
    dashboard_policy.rb

  services/
    connectors/
      base.rb
      postgresql.rb
      mysql.rb
      rest_api.rb
      csv.rb
      xlsx.rb

    ingestion/
      orchestrator.rb
      importer.rb
      synchronizer.rb
      schema_inspector.rb
      normalizer.rb
      batch_publisher.rb

    data_modeling/
      dataset_builder.rb
      relationship_resolver.rb
      schema_validator.rb

    query_engine/
      executor.rb
      validator.rb
      dataset_resolver.rb
      metric_resolver.rb
      dimension_resolver.rb
      relationship_resolver.rb
      filter_builder.rb
      sql_builder.rb
      result_formatter.rb
      cache_manager.rb

    visualization/
      chart_data_builder.rb

  jobs/
    test_data_source_connection_job.rb
    discover_data_source_schema_job.rb
    sync_data_source_job.rb
    ingest_data_table_job.rb
    normalize_ingestion_batch_job.rb
    materialize_dataset_job.rb
    refresh_dataset_job.rb
    export_report_job.rb

  views/
    data_sources/
    datasets/
    reports/
    dashboards/

  javascript/
    controllers/
      report_builder_controller.js
      dashboard_builder_controller.js
      chart_controller.js
      filter_controller.js
```

No es necesario crear todas las clases desde el primer commit. La
estructura define límites previstos; implementar cada pieza al llegar a
su fase.

------------------------------------------------------------------------

## 17. Roadmap de implementación

Estimación inicial: ocho semanas para un desarrollador con experiencia
en Rails y dedicación principal. Es una estimación de planificación, no
una garantía. La integración con fuentes reales, seguridad, UX y volumen
de datos pueden modificarla.

### Semana 1 --- Foundation

-   Crear aplicación Rails.
-   Configurar PostgreSQL, Redis y Sidekiq.
-   Configurar Docker Compose.
-   Configurar autenticación.
-   Crear organizations y memberships.
-   Implementar tenant context.
-   Implementar roles iniciales.
-   Crear políticas Pundit.
-   Configurar RSpec, lint y CI.

**Entregable:** aplicación segura en su base, con usuarios y
organizaciones.

### Semana 2 --- Data Sources

-   Crear modelo DataSource.
-   Implementar cifrado de credenciales.
-   Crear contrato Connector.
-   Implementar PostgreSQL connector.
-   Implementar MySQL connector.
-   Implementar test connection.
-   Implementar schema discovery.
-   Crear UI para registrar y explorar fuentes.

**Entregable:** el usuario puede conectar una base y descubrir sus
tablas.

### Semana 3 --- Data Ingestion

-   Implementar CSV.
-   Implementar XLSX.
-   Crear framework REST API.
-   Implementar SyncJob e IngestionBatch.
-   Implementar extracción paginada.
-   Implementar staging.
-   Implementar normalización.
-   Implementar full refresh.
-   Implementar estrategia incremental básica.
-   Implementar reintentos, locks y logs.

**Entregable:** datos importados de forma repetible y auditable.

### Semana 4 --- Data Modeling

-   Crear datasets.
-   Crear dimensiones.
-   Crear métricas.
-   Crear relaciones.
-   Crear versiones de datasets.
-   Validar tipos y campos.
-   Implementar UI de modelado.
-   Definir primera estrategia de materialización.

**Entregable:** datasets analíticos reutilizables.

### Semana 5 --- Query Engine

-   Definir DSL.
-   Implementar validación.
-   Implementar resolución de dimensiones.
-   Implementar resolución de métricas.
-   Implementar joins permitidos.
-   Implementar filtros.
-   Implementar SQL parametrizado.
-   Implementar límites y timeout.
-   Implementar result formatter.
-   Registrar query executions.
-   Agregar caché inicial.

**Entregable:** ejecución segura de consultas estructuradas.

### Semana 6 --- Report Builder

-   Crear selector de datasets.
-   Crear selector de dimensiones y métricas.
-   Crear filtros.
-   Crear orden y límite.
-   Integrar ECharts.
-   Implementar tablas y KPI.
-   Implementar vista previa.
-   Guardar y editar reportes.

**Entregable:** reportes reutilizables creados por usuarios.

### Semana 7 --- Dashboard Builder

-   Crear dashboards.
-   Agregar reportes como widgets.
-   Implementar layout.
-   Implementar drag and drop.
-   Implementar resize.
-   Implementar filtros globales iniciales.
-   Implementar modo lectura.
-   Validar permisos de widgets.

**Entregable:** dashboards interactivos compuestos por reportes.

### Semana 8 --- Hardening y release

-   Pruebas de aislamiento multi-tenant.
-   Pruebas de seguridad de conectores.
-   Pruebas de SQL injection y autorización.
-   Pruebas de ingesta parcial y reintentos.
-   Pruebas de rendimiento.
-   Exportación CSV.
-   Manejo de errores.
-   Observabilidad.
-   Documentación.
-   Backup y restore.
-   Deploy de staging y producción.

**Entregable:** MVP desplegable y validado.

------------------------------------------------------------------------

## 18. Criterios de aceptación del MVP

### 18.1 Organizaciones y seguridad

-   Un usuario no puede consultar recursos de otra organización.
-   Las políticas se aplican en UI, controladores, jobs y servicios.
-   Las credenciales no aparecen en logs ni respuestas.
-   Los roles limitan correctamente las operaciones.
-   Hay pruebas negativas de acceso cruzado.

### 18.2 Fuentes

-   Se puede registrar PostgreSQL y MySQL.
-   Se puede validar una conexión.
-   Se puede descubrir esquema y tablas.
-   Se puede revocar una fuente.
-   Los errores de conexión son visibles sin filtrar secretos.

### 18.3 Ingesta

-   Se puede importar CSV y XLSX.
-   Se puede consumir una API REST paginada.
-   Los jobs son idempotentes o documentan sus límites.
-   Un reintento no duplica datos.
-   Los fallos quedan registrados.
-   Un lote inválido no reemplaza una materialización válida.
-   Se conoce cuándo se sincronizó cada fuente.

### 18.4 Modelado

-   Se puede crear un dataset.
-   Se pueden definir dimensiones y métricas.
-   Se pueden establecer relaciones permitidas.
-   Los cambios de definición generan una versión.
-   Se detectan campos inexistentes o tipos incompatibles.

### 18.5 Query Engine

-   Acepta solo datasets y campos autorizados.
-   Parametriza valores.
-   Rechaza operadores y campos desconocidos.
-   Aplica límites y timeout.
-   No permite escrituras.
-   Devuelve resultados normalizados.
-   Registra duración y estado de ejecución.

### 18.6 Reportes y dashboards

-   Se puede crear y guardar un reporte.
-   Se puede ejecutar y visualizar.
-   Se pueden utilizar KPI, tablas y gráficos básicos.
-   Se puede agregar un reporte a un dashboard.
-   Se pueden mover y redimensionar widgets.
-   Los filtros globales se aplican solo cuando existe un mapeo válido.
-   Los permisos se respetan en cada widget.

### 18.7 Operación

-   CI ejecuta tests y lint.
-   Los jobs fallidos pueden inspeccionarse.
-   Hay logs estructurados.
-   Hay backup y procedimiento probado de restore.
-   Hay documentación de configuración y despliegue.

------------------------------------------------------------------------

## 19. Testing y calidad

### 19.1 Pirámide de tests

**Unit tests**

-   Resolución de métricas.
-   Resolución de dimensiones.
-   Validación de filtros.
-   SQL builder.
-   Normalización.
-   Reglas de relaciones.
-   Formateo de resultados.

**Integration tests**

-   Conectores reales en contenedores de test.
-   Ingesta y publicación de lotes.
-   Transacciones y materializaciones.
-   Query Engine contra PostgreSQL.
-   Caché e invalidación.
-   Jobs y reintentos.

**Request tests**

-   Autorización.
-   Aislamiento entre tenants.
-   Validación de parámetros.
-   Respuestas y errores.
-   Exportaciones.

**System tests**

-   Crear organización.
-   Conectar fuente.
-   Importar datos.
-   Crear dataset.
-   Crear reporte.
-   Construir dashboard.
-   Consultar dashboard como viewer.

### 19.2 Casos críticos

-   Dos organizaciones con recursos de igual nombre.
-   Intento de utilizar dataset de otro tenant.
-   Credenciales inválidas.
-   API con rate limit.
-   Fuente que desaparece durante la ingesta.
-   Esquema que cambia.
-   Cursor incremental repetido.
-   Job duplicado.
-   Importación parcialmente fallida.
-   Consulta demasiado costosa.
-   Campo desconocido.
-   Filtro con valor malicioso.
-   Dashboard con reporte revocado.
-   Cambio de versión de dataset que rompe un reporte.

------------------------------------------------------------------------

## 20. Seguridad

La plataforma ejecutará consultas sobre fuentes externas y almacenará
datos de negocio. La seguridad debe ser una característica estructural.

### 20.1 Controles obligatorios

-   Autenticación segura.
-   Autorización server-side.
-   Aislamiento por organización.
-   Cifrado de secretos.
-   TLS.
-   Protección contra SSRF.
-   Protección contra SQL injection.
-   Conexiones externas read-only.
-   Timeouts.
-   Límites de filas y memoria.
-   Rate limiting.
-   Auditoría.
-   Gestión de sesiones.
-   Protección CSRF.
-   Validación de archivos.
-   Restricción de tipos y tamaños de archivos.
-   Retención y eliminación de datos.
-   Backups cifrados.
-   Gestión de secretos fuera del repositorio.

### 20.2 Archivos

-   Validar extensión y MIME real.
-   Limitar tamaño y cantidad de filas.
-   Evitar ejecutar macros.
-   No evaluar fórmulas como código.
-   Prevenir CSV formula injection en archivos exportados.
-   Procesar archivos fuera del request web.
-   Limpiar archivos temporales.
-   Aplicar antivirus o escaneo cuando el entorno lo requiera.

### 20.3 Consultas

-   Usar parámetros para valores.
-   Resolver identificadores desde metadata confiable.
-   Restringir SQL Editor a usuarios técnicos.
-   Utilizar conexiones read-only.
-   Configurar statement timeout en PostgreSQL.
-   Controlar concurrencia.
-   No exponer errores internos al usuario final.

------------------------------------------------------------------------

## 21. Observabilidad y operación

### 21.1 Eventos a registrar

-   Conexión probada.
-   Fuente creada, actualizada o revocada.
-   Sincronización iniciada, completada o fallida.
-   Registros procesados y rechazados.
-   Dataset materializado.
-   Reporte ejecutado.
-   Consulta fallida o cancelada.
-   Dashboard modificado.
-   Cambio de permisos.

### 21.2 Métricas

-   Duración de sincronización por fuente.
-   Filas procesadas por minuto.
-   Tasa de fallos de ingesta.
-   Tiempo de ejecución de consultas.
-   Cache hit ratio.
-   Consultas concurrentes.
-   Tiempo de respuesta de dashboards.
-   Tamaño de almacenamiento por organización.
-   Profundidad de cola de Sidekiq.

### 21.3 Diagnóstico

Cada operación debe tener un identificador de correlación. Los errores
deben mostrar al usuario un mensaje accionable y mantener detalles
técnicos en logs protegidos.

------------------------------------------------------------------------

## 22. Deployment e infraestructura

### 22.1 Entornos

-   Development.
-   Test.
-   Staging.
-   Production.

### 22.2 Servicios iniciales

``` text
web        Rails web process
worker     Sidekiq
postgres   PostgreSQL
redis      Redis
```

En producción, usar servicios administrados cuando sea viable para
PostgreSQL y Redis.

### 22.3 Requisitos

-   Variables de entorno y secret manager.
-   Health checks.
-   Migraciones controladas.
-   Backups automáticos.
-   Pruebas periódicas de restore.
-   TLS.
-   Logs centralizados.
-   Monitoreo de procesos.
-   Límites de recursos.
-   Política de retención.
-   Deploy con rollback documentado.

### 22.4 Escalado futuro

Si aumenta la carga:

1.  Separar workers de ingesta y de consultas.
2.  Incorporar pools y límites por organización.
3.  Usar read replicas cuando sea apropiado.
4.  Agregar materializaciones y pre-aggregations.
5.  Particionar tablas grandes.
6.  Evaluar ClickHouse u otro warehouse.
7.  Separar servicios solo si la operación lo requiere.

------------------------------------------------------------------------

## 23. Funcionalidades posteriores al MVP

Orden sugerido:

### Fase 2 --- Colaboración y distribución

-   Compartir dashboards.
-   Links con expiración.
-   Permisos más granulares.
-   Exportación PDF y XLSX.
-   Reportes programados.
-   Suscripciones por email.
-   Alertas por umbrales.

### Fase 3 --- Analítica avanzada

-   SQL Editor completo.
-   Métricas calculadas avanzadas.
-   Variables y parámetros.
-   Drill-down.
-   Drill-through.
-   Comparaciones de períodos.
-   Filtros encadenados.
-   Pre-aggregations.
-   Materialized views administradas.

### Fase 4 --- Escala y ecosistema

-   ClickHouse u otro motor analítico.
-   Nuevos conectores.
-   Webhooks.
-   D.  
-   API pública.
-   SDK de conectores.
-   Embedded analytics.
-   Row-level security avanzada.
-   Auditoría y gobierno de datos ampliados.

### Fase 5 --- Asistencia inteligente

-   Generación de consultas desde lenguaje natural.
-   Sugerencias de gráficos.
-   Detección de anomalías.
-   Resúmenes automáticos.
-   Explicación de métricas.

La IA no debe tener acceso libre a SQL o datos sensibles. Debe operar
sobre el semantic layer y respetar los mismos permisos del usuario.

------------------------------------------------------------------------

## 24. Riesgos y mitigaciones

  -----------------------------------------------------------------------
  Riesgo                              Mitigación
  ----------------------------------- -----------------------------------
  Consultas lentas                    Límites, índices, caché y
                                      materialización

  Fuentes heterogéneas                Contratos de conectores y
                                      normalización

  Cambios de esquema                  Schema discovery y versionado

  Datos duplicados                    Idempotencia, claves y checkpoints

  Fuga entre tenants                  Scoping obligatorio y pruebas
                                      negativas

  SQL injection                       DSL, parámetros y allowlists

  SSRF                                Validación de destinos y
                                      restricciones de red

  Costos de almacenamiento            Retención y cuotas

  Métricas inconsistentes             Semantic layer centralizada

  Dashboard difícil de mantener       Reportes reutilizables y
                                      versionados

  Crecimiento prematuro de            Modular monolith y roadmap por
  complejidad                         evidencia
  -----------------------------------------------------------------------

------------------------------------------------------------------------

## 25. Decisiones cerradas y decisiones pendientes

### 25.1 Decisiones recomendadas para iniciar

  Tema             Decisión
  ---------------- ----------------------------------------
  Producto         Plataforma BI self-service
  Usuarios         Business users y técnicos
  Fuentes          PostgreSQL, MySQL, REST, CSV, XLSX
  Arquitectura     Modular monolith
  Multi-tenancy    Organization + Membership
  Almacenamiento   PostgreSQL centralizado
  Ingesta          ETL/ELT con Sidekiq
  Semantic layer   Datasets, dimensiones y métricas
  Query Engine     DSL estructurada y SQL parametrizado
  Frontend         Hotwire + Stimulus
  Charts           Apache ECharts
  Testing          RSpec + tests de integración y sistema

### 25.2 Decisiones que deben validarse al iniciar

1.  ¿Los datos analíticos vivirán en el mismo PostgreSQL que la metadata
    o en una instancia separada? Para desarrollo puede ser la misma;
    para producción conviene evaluar separación por carga y aislamiento.
2.  ¿Cuál será el volumen esperado por organización y por tabla?
3.  ¿Qué APIs concretas deben soportarse primero?
4.  ¿Qué formatos de autenticación REST se requieren: API key, Bearer
    token, OAuth2?
5.  ¿Qué política de retención y eliminación se aplicará?
6.  ¿Se permitirá que usuarios técnicos creen SQL personalizado desde el
    MVP?
7.  ¿Se necesita compartir dashboards fuera de la organización?
8.  ¿Qué límites de consulta y sincronización se aplicarán por plan o
    tenant?

No es necesario resolver todas estas preguntas para crear el esqueleto
del proyecto. Sí deben resolverse antes de implementar la parte
afectada.

------------------------------------------------------------------------

## 26. Orden recomendado de los primeros tickets

### Epic 1 --- Project foundation

-   Crear repositorio y aplicación Rails.
-   Configurar Ruby y Rails.
-   Configurar PostgreSQL y Redis.
-   Configurar Docker Compose.
-   Configurar CI.
-   Configurar RSpec y lint.
-   Documentar setup local.

### Epic 2 --- Identity and tenancy

-   Crear Organization.
-   Crear Membership.
-   Crear roles.
-   Implementar tenant context.
-   Implementar policies.
-   Agregar pruebas de aislamiento.

### Epic 3 --- Data source management

-   Crear DataSource.
-   Implementar secret encryption.
-   Implementar Connector base.
-   Implementar PostgreSQL adapter.
-   Implementar test connection.
-   Implementar schema discovery.
-   Crear UI de conexiones.

### Epic 4 --- Ingestion

-   Crear SyncJob e IngestionBatch.
-   Implementar extracción.
-   Implementar staging.
-   Implementar normalización.
-   Implementar full refresh.
-   Implementar incremental sync.
-   Agregar CSV y XLSX.
-   Agregar REST API.

### Epic 5 --- Semantic modeling

-   Crear Dataset y DatasetVersion.
-   Crear Dimension y Metric.
-   Crear DatasetRelationship.
-   Implementar validación.
-   Implementar materialización.

### Epic 6 --- Query engine

-   Definir query DSL.
-   Implementar validator.
-   Implementar resolvers.
-   Implementar SQL builder.
-   Implementar executor.
-   Implementar límites.
-   Implementar caché.
-   Agregar tests de seguridad.

### Epic 7 --- Reports and dashboards

-   Crear Report.
-   Implementar visualizaciones.
-   Crear Dashboard.
-   Crear DashboardWidget.
-   Implementar layout.
-   Implementar filtros.
-   Agregar exportación CSV.

### Epic 8 --- Release readiness

-   Completar pruebas de autorización.
-   Pruebas de carga iniciales.
-   Observabilidad.
-   Backups y restore.
-   Documentación operativa.
-   Deploy staging.
-   Validación de aceptación.
-   Release MVP.

------------------------------------------------------------------------

## 27. Definition of Done

Una funcionalidad se considera terminada cuando:

-   Cumple los criterios funcionales.
-   Tiene autorización server-side.
-   Respeta el tenant context.
-   Tiene tests apropiados.
-   Maneja errores y estados de carga.
-   No filtra secretos ni datos sensibles.
-   Tiene logs y trazabilidad cuando corresponde.
-   Está documentada.
-   Pasa CI.
-   Fue validada en staging cuando afecta un flujo completo.

------------------------------------------------------------------------

## 28. Primer objetivo de producto

El primer flujo end-to-end que debe funcionar es:

1.  Un usuario crea una organización.
2.  Registra una conexión PostgreSQL.
3.  Prueba la conexión.
4.  Descubre las tablas disponibles.
5.  Selecciona una tabla para importar.
6.  Ejecuta una sincronización.
7.  Crea un dataset sobre los datos importados.
8.  Define una dimensión y una métrica.
9.  Construye un reporte de tabla o barras.
10. Guarda el reporte.
11. Lo agrega a un dashboard.
12. Un usuario Viewer de la misma organización abre el dashboard.
13. Un usuario de otra organización no puede acceder a ese recurso.

Este flujo debe ser la primera demostración real de la plataforma. Es
más valioso que desarrollar muchas pantallas aisladas sin completar el
recorrido de datos.

------------------------------------------------------------------------

## 29. Instrucción inicial para comenzar el desarrollo

Comenzar por Foundation e Identity/Tenancy. No implementar todavía el
Query Engine, Dashboard Builder ni conectores adicionales.

El primer incremento debe entregar:

-   Aplicación Rails ejecutable localmente.
-   PostgreSQL y Redis.
-   Sidekiq operativo.
-   Autenticación.
-   Organizations y Memberships.
-   Roles iniciales.
-   Tenant context.
-   Policies.
-   Tests de aislamiento.
-   CI funcional.
-   README de instalación y ejecución.

Antes de continuar, revisar el diseño de tenancy y seguridad. La
plataforma manejará datos de múltiples organizaciones; corregir esa base
después de desarrollar los módulos analíticos sería costoso.

------------------------------------------------------------------------

## 30. Referencias técnicas

Consultar la documentación oficial durante la implementación y verificar
compatibilidad con las versiones fijadas en el proyecto.

-   Ruby on Rails: https://guides.rubyonrails.org/
-   PostgreSQL: https://www.postgresql.org/docs/
-   Sidekiq: https://sidekiq.org/
-   Hotwire: https://hotwired.dev/
-   Stimulus: https://stimulus.hotwired.dev/
-   Apache ECharts: https://echarts.apache.org/
-   RSpec Rails: https://rspec.info/
-   Pundit: https://github.com/varvet/pundit
-   Devise: https://github.com/heartcombo/devise
-   Docker: https://docs.docker.com/

------------------------------------------------------------------------

## Resumen final

La solución propuesta es una plataforma BI self-service multi-tenant
construida sobre Ruby on Rails, con PostgreSQL como almacenamiento
inicial, Sidekiq para ingesta y procesamiento, una semantic layer para
representar conceptos de negocio, un Query Engine basado en una DSL
segura y Apache ECharts para visualización.

El MVP debe demostrar un flujo completo desde la conexión de una fuente
hasta la visualización de un dashboard, con aislamiento entre
organizaciones y controles de seguridad desde el inicio.

La prioridad no es replicar todas las funcionalidades de Power BI. Es
construir fundamentos sólidos ---conectores, ingesta, modelado semántico
y consultas--- que permitan agregar funcionalidades sin reescribir la
arquitectura.
