---
{
  "title": "Depuración",
  "titleTemplate": ":title · Colaboradores · Tuist",
  "description": "Usa agentes de programación y ejecuciones locales para depurar problemas en Tuist."
}
---
# Depuración {#debugging}

Ser abierto es una ventaja práctica: el código está disponible, puedes ejecutarlo localmente y puedes usar agentes de programación para responder preguntas más rápido y depurar posibles errores en el código base.

Si encuentras documentación faltante o incompleta mientras depuras, actualiza la documentación en inglés en `server/priv/docs/en` y abre un PR.

## Captura volcados de hilos en CI {#thread-dump-ci}

Cuando la CLI se cuelga de forma intermitente, puedes capturar un volcado de hilos sin detener el proceso. Habilita el manejador de señales y envía `SIGUSR1` al proceso en `tuist` ejecución.

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

Si `TUIST_THREAD_DUMP_SAMPLE` no está configurada, el manejador imprime la pila del hilo actual. La salida se escribe en stderr, por lo que aparece en los logs de CI.

## Usa agentes de programación {#use-coding-agents}

Los agentes de programación son útiles para:

- Buscar en el código base dónde se implementa un comportamiento.
- Reproducir problemas localmente e iterar rápidamente.
- Rastrear cómo fluyen las entradas a través de Tuist para encontrar la causa raíz.

Comparte la reproducción más pequeña que puedas y dirige el agente al componente específico (CLI, servidor, caché, documentación o manual). Cuanto más enfocado sea el alcance, más rápido y preciso será el proceso de depuración.

### Prompts de uso frecuente (FNP) {#frequently-needed-prompts}

#### Generación de proyectos inesperada {#unexpected-project-generation}

La generación del proyecto me está dando algo que no espero. Ejecuta la CLI de Tuist contra mi proyecto en `/path/to/project` para entender por qué está ocurriendo esto. Rastrea el pipeline del generador y señala las rutas de código responsables del resultado.

#### Error reproducible en proyectos generados {#reproducible-bug-in-generated-projects}

Esto parece un bug en los proyectos generados. Crea un proyecto reproducible en `examples/`, usando ejemplos existentes como referencia. Añade un test de aceptación que falle, ejecútalo mediante `xcodebuild` con solo ese test seleccionado, corrige el problema, vuelve a ejecutar el test para confirmar que pasa y abre un PR.
