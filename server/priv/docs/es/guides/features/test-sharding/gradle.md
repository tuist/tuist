---
{
  "title": "Test Sharding de Gradle",
  "titleTemplate": ":title · Test Sharding · Funcionalidades · Guías · Tuist",
  "description": "Distribuye tests de Gradle en múltiples runners de CI con Tuist Test Sharding."
}
---
# Test sharding de Gradle {#gradle-test-sharding}

El plugin de Gradle de Tuist incluye soporte integrado para test sharding. Planifica los test suites que Tuist registró en ejecuciones de CI anteriores de las tareas de test de tus proyectos y usa el servidor de Tuist para crear planes de shards equilibrados basados en datos de tiempo históricos.

> [!IMPORTANT]
> **Requisitos**
>
> - <.localized_link href="/guides/features/test-insights/gradle">Test insights</.localized_link> deben estar configurados

## Cómo funciona {#how-it-works}

El test sharding sigue un flujo de trabajo de dos fases:

1. **Fase de compilación:** Tuist crea un **plan de shards** en el servidor a partir de los test suites registrados para tus proyectos. El servidor usa datos históricos de tiempo de test de los últimos 30 días para distribuir los tests entre los shards de modo que cada shard tome aproximadamente la misma cantidad de tiempo. La fase de compilación genera una **matriz de shards** que tu sistema de CI usa para generar runners en paralelo.
2. **Fase de test:** Cada runner de CI recibe un **índice de shard** y ejecuta solo los tests asignados a ese shard. El último shard también ejecuta todos los test suites que no están asignados a otro shard.

## Fase de compilación {#build-phase}

Prepara los shards de test usando la tarea `tuistPrepareTestShards`:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5
```

Esta tarea:
1. Encuentra los proyectos que tienen la tarea de test para dividir en shards, sin compilarlos
2. Crea un plan de shards en el servidor de Tuist a partir de los test suites y tiempos registrados para esos proyectos en los últimos 30 días
3. Genera una matriz de shards para tu sistema de CI

Cuando aún no se ha registrado ningún test suite, por ejemplo en la primera ejecución, el plan tiene un único shard que ejecuta todos los tests.

### Opciones de compilación {#build-options}

Configura el sharding mediante propiedades del proyecto de Gradle:

| Propiedad | Descripción |
|----------|-------------|
| `-PtuistShardMax=<N>` | Número máximo de shards (predeterminado: 2) |
| `-PtuistShardMin=<N>` | Número mínimo de shards |
| `-PtuistShardMaxDuration=<MS>` | Duración máxima objetivo por shard en milisegundos |
| `-PtuistShardTestTask=<NAME>` | Tarea de test cuyos tests se dividen en shards, por ejemplo `testDebugUnitTest`. Por defecto, todas las tareas de test en la compilación |

Los proyectos de Android con múltiples variantes de compilación tienen una tarea de test unitario por variante. Establece `-PtuistShardTestTask` en la variante que ejecutan tus shards para que solo se planifiquen los proyectos que la tengan:

```sh
./gradlew tuistPrepareTestShards \
  -PtuistShardMax=5 \
  -PtuistShardTestTask=testDebugUnitTest
```

La referencia del shard se deriva automáticamente de las variables de entorno de CI (`GITHUB_RUN_ID`, `CI_PIPELINE_ID`, etc.) o puede establecerse explícitamente mediante la variable de entorno `TUIST_SHARD_REFERENCE`.

## Fase de test {#test-phase}

Cada runner de shard ejecuta los tests asignados usando la tarea estándar `test`. Cuando se establece `TUIST_SHARD_INDEX`, el plugin obtiene automáticamente la asignación de shards del servidor y filtra la ejecución de tests para incluir solo los test suites asignados. Las tareas de test en proyectos sin suites asignadas al shard se omiten.

El último shard ejecuta todas las tareas de test y excluye los suites asignados a los otros shards, de modo que los suites que aún no tienen ejecuciones registradas, como los recién añadidos, se ejecutan de todos modos.

```sh
TUIST_SHARD_INDEX=0 ./gradlew test
```

Si estableces `-PtuistShardTestTask` en la fase de compilación, ejecuta esa misma tarea en cada shard, por ejemplo `./gradlew testDebugUnitTest`.

## Integración continua {#continuous-integration}

<!-- @snippet: ./_ci-providers -->

Cada trabajo de compilación y shard necesita autenticarse. En GitHub Actions y CircleCI, y en Bitrise con una <.localized_link href="/guides/server/authentication#bitrise">política de confianza</.localized_link>, el plugin inicia sesión con la identidad OIDC del trabajo una vez habilitada, por ejemplo, con `permissions: id-token: write` en GitHub Actions. De lo contrario, expón un token de cuenta como `TUIST_TOKEN`. Consulta la <.localized_link href="/guides/server/authentication#gradle-plugin-authentication">autenticación del plugin de Gradle</.localized_link>. Los siguientes ejemplos omiten ese paso.

### GitHub Actions {#github-actions}

Usa una estrategia de matriz para ejecutar shards en paralelo:

```yaml
name: Tests
on: [pull_request]

jobs:
  build:
    name: Build test shards
    runs-on: ubuntu-latest
    outputs:
      matrix: ${{ steps.build.outputs.matrix }}
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: 'temurin'
          java-version: '17'
      - uses: gradle/actions/setup-gradle@v4
      - id: build
        run: ./gradlew tuistPrepareTestShards -PtuistShardMax=5

  test:
    name: "Shard #${{ matrix.shard }}"
    needs: build
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        shard: ${{ fromJson(needs.build.outputs.matrix).shard }}
    env:
      TUIST_SHARD_INDEX: ${{ matrix.shard }}
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: 'temurin'
          java-version: '17'
      - uses: gradle/actions/setup-gradle@v4
      - run: ./gradlew test
```

### GitLab CI {#gitlab-ci}

Tuist genera un `.tuist-shard-child-pipeline.yml` que puedes desencadenar como un [pipeline hijo](https://docs.gitlab.com/ci/pipelines/downstream_pipelines/#parent-child-pipelines). Define un trabajo de plantilla `.tuist-shard` que extienden los trabajos de shard generados:

```yaml
# .gitlab-ci.yml
stages:
  - build
  - test

build-shards:
  stage: build
  script:
    - ./gradlew tuistPrepareTestShards -PtuistShardMax=5
  artifacts:
    paths:
      - .tuist-shard-child-pipeline.yml

test-shards:
  stage: test
  needs: [build-shards]
  trigger:
    include:
      - artifact: .tuist-shard-child-pipeline.yml
        job: build-shards
    strategy: depend
```

El pipeline hijo necesita una plantilla de trabajo `.tuist-shard`:

```yaml
# .gitlab/shard-template.yml
.tuist-shard:
  script:
    - ./gradlew test
```

### CircleCI {#circleci}

Tuist genera un `.tuist-shard-continuation.json` con parámetros para el [orb de continuación](https://circleci.com/developer/orbs/orb/circleci/continuation):

```yaml
# .circleci/config.yml
version: 2.1
setup: true

orbs:
  continuation: circleci/continuation@1

jobs:
  build-shards:
    docker:
      - image: cimg/openjdk:17.0
    steps:
      - checkout
      - run:
          name: Build and plan shards
          command: |
            ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      - continuation/continue:
          configuration_path: .circleci/continue-config.yml
          parameters: .tuist-shard-continuation.json

workflows:
  setup:
    jobs:
      - build-shards
```

```yaml
# .circleci/continue-config.yml
version: 2.1

parameters:
  shard-indices:
    type: string
    default: ""
  shard-count:
    type: integer
    default: 0

jobs:
  test-shard:
    docker:
      - image: cimg/openjdk:17.0
    parameters:
      shard-index:
        type: integer
    steps:
      - checkout
      - run:
          name: Run shard
          command: |
            export TUIST_SHARD_INDEX=<< parameters.shard-index >>
            ./gradlew test

workflows:
  test:
    jobs:
      - test-shard:
          matrix:
            parameters:
              shard-index: [<< pipeline.parameters.shard-indices >>]
```

### Buildkite {#buildkite}

Tuist genera un `.tuist-shard-pipeline.yml` con un paso por shard. Súbelo con `buildkite-agent pipeline upload`:

```yaml
# pipeline.yml
steps:
  - label: "Build test shards"
    command: |
      ./gradlew tuistPrepareTestShards -PtuistShardMax=5
      buildkite-agent pipeline upload .tuist-shard-pipeline.yml
```

Cada paso generado tiene `TUIST_SHARD_INDEX` configurado en su entorno. Añade el comando de test a cada paso de shard usando un script compartido:

```bash
# .buildkite/shard-step.sh
#!/bin/bash
./gradlew test
```

### Codemagic {#codemagic}

Codemagic no admite trabajos de matriz dinámicos, así que define un workflow separado por shard. Tuist escribe `TUIST_SHARD_MATRIX` y `TUIST_SHARD_COUNT` en el archivo `CM_ENV` para usarlos dentro de cada workflow:

```yaml
# codemagic.yaml
workflows:
  build-shards:
    name: Build test shards
    instance_type: linux_x2
    environment:
      java: 17
    scripts:
      - name: Build and plan shards
        script: |
          ./gradlew tuistPrepareTestShards -PtuistShardMax=5

  test-shard-0: &shard-workflow
    name: "Shard #0"
    instance_type: linux_x2
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 0
    scripts:
      - name: Run shard
        script: |
          ./gradlew test

  test-shard-1:
    <<: *shard-workflow
    name: "Shard #1"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 1

  test-shard-2:
    <<: *shard-workflow
    name: "Shard #2"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 2

  test-shard-3:
    <<: *shard-workflow
    name: "Shard #3"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 3

  test-shard-4:
    <<: *shard-workflow
    name: "Shard #4"
    environment:
      java: 17
      vars:
        TUIST_SHARD_INDEX: 4
```

### Bitrise {#bitrise}

En Bitrise, Tuist escribe `.tuist-shard-matrix.json` en `BITRISE_DEPLOY_DIR`, poniéndolo a disposición como un artefacto de compilación para las etapas posteriores del pipeline. Usa Bitrise Pipelines con workflows paralelos predefinidos:

```yaml
# bitrise.yml
pipelines:
  test-pipeline:
    stages:
      - build-stage: {}
      - test-stage: {}

stages:
  build-stage:
    workflows:
      - build-shards: {}
  test-stage:
    workflows:
      - test-shard-0: {}
      - test-shard-1: {}
      - test-shard-2: {}
      - test-shard-3: {}
      - test-shard-4: {}

workflows:
  build-shards:
    steps:
      - script:
          title: Build and plan shards
          inputs:
            - content: |
                ./gradlew tuistPrepareTestShards -PtuistShardMax=5

  test-shard-0: &shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 0
    steps:
      - script:
          title: Run shard
          inputs:
            - content: |
                ./gradlew test
  test-shard-1:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 1
  test-shard-2:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 2
  test-shard-3:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 3
  test-shard-4:
    <<: *shard-workflow
    envs:
      - TUIST_SHARD_INDEX: 4
```

> [!TIP]
> Bitrise no admite la creación dinámica de trabajos en paralelo en tiempo de ejecución. Define un número fijo de workflows de shard en las etapas de tu pipeline; los workflows dentro de una misma etapa se ejecutan en paralelo automáticamente.

