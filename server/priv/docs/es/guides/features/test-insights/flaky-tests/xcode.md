---
{
  "title": "Tests inestables en Xcode",
  "titleTemplate": ":title · Tests inestables · Análisis de tests · Funcionalidades · Guías · Tuist",
  "description": "Detecta, gestiona y pon en cuarentena tests inestables en proyectos de Xcode con Tuist."
}
---
# Tests inestables en Xcode {#xcode-flaky-tests}

> [!IMPORTANT]
> **Requisitos**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Análisis de tests de Xcode</.localized_link> configurado. Tuist detecta tests inestables a partir de los eventos de análisis de tests subidos en cada ejecución de tests.

<!-- @snippet: ./_intro -->

![Página de tests inestables](/images/guides/features/test-insights/flaky-tests-page.png)

## Cómo funciona la detección de tests inestables {#how-it-works}

Tuist detecta tests inestables de dos formas:

### Reintentos de tests {#test-retries}

Cuando ejecutas tests con la funcionalidad de reintento, Tuist analiza los resultados de cada intento. Si un test falla en algunos intentos pero pasa en otros, se marca como inestable.

Pasa `-retry-tests-on-failure` o `-test-iterations` a través de `tuist xcodebuild test`:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![Detalle de caso de test inestable](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## Cuarentena de tests inestables {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Un test en cuarentena está en uno de estos dos modos:

- **Silenciado**: el test sigue ejecutándose, pero `tuist xcodebuild test` oculta el fallo. Los fallos siguen alimentando el detector de tests inestables, por lo que puedes seguir supervisando el test sin romper la compilación. Elige esta opción para un test que estés investigando activamente.
- **Omitido**: xcodebuild recibe `-skip-testing <identifier>`, por lo que el test nunca se inicia. No produce nuevos resultados y desaparece del panel de tests inestables hasta que lo vuelvas a habilitar. Elige esta opción cuando el test esté roto, sea lento o sea tan persistentemente inestable que ejecutarlo solo suponga un desperdicio de minutos de CI.

<!-- @snippet: ./_quarantined-passing -->

### Ejecutar tests {#running-tests}

`tuist xcodebuild test` es un wrapper de paso que respeta ambos modos automáticamente. Úsalo de la misma forma en que llamarías a xcodebuild:

```sh
tuist xcodebuild test -scheme MyScheme
```

Los tests omitidos se añaden a tu invocación de xcodebuild como `-skip-testing <identifier>` y nunca se inician. Los tests silenciados se ejecutan con normalidad; si fallan, el fallo se oculta en el estado de la compilación resultante.

#### Omitir la cuarentena {#bypassing-quarantine}

`tuist xcodebuild test` acepta `--skip-quarantine` para ejecutarlo todo, incluidos los tests silenciados y omitidos:

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### Llamar a xcodebuild directamente {#calling-xcodebuild-directly}

Si no puedes usar `tuist xcodebuild test`, expande tú mismo los tests en cuarentena en argumentos `-skip-testing` con `tuist test case list`:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

Este es el comportamiento seguro por defecto fuera de `tuist xcodebuild test`: el enmascaramiento de fallos para tests silenciados solo ocurre cuando usas ese comando, por lo que omitir ambos modos evita fallos espurios en CI. Si necesitas un control más fino, usa `tuist xcodebuild test` en su lugar.

## Pruebas de estrés en tests nuevos {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Un caso de test se considera nuevo cuando no se ha ejecutado en CI en los últimos 90 días en la rama por defecto del proyecto, o en un commit que haya llegado a ella. Con una cola de merge, un caso de test ejecutado por la cola se conoce una vez que el commit de la cola llega, y sigue siendo nuevo si la cola lo descarta. Los commits se comparan a través del <.localized_link href="/guides/features/test-insights/xcode#git-history">historial de Git</.localized_link> que Tuist recopila en CI.

<!-- @snippet: ./_stress-modes -->

Pásalo antes de los argumentos de paso, o establece `TUIST_TEST_STRESS_NEW_TESTS` para variar el modo por carril de CI:

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

Las reejecuciones reutilizan lo que se compiló en el primer pase.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
