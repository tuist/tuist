---
{
  "title": "Compatibilidad",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Durante cuánto tiempo el servidor de Tuist admite versiones anteriores de la CLI, qué implica la ventana de compatibilidad para las actualizaciones y qué ocurre con las versiones fuera de ella."
}
---

# Compatibilidad {#compatibility}

La CLI de Tuist se comunica con el servidor de Tuist para funcionalidades como la caché, el análisis de compilaciones y tests, las previsualizaciones y el registro. El servidor se actualiza de forma continua e independiente de cuándo actualices la CLI, por lo que un cambio en el servidor no debe romper la versión de la CLI que estás ejecutando. Para garantizarlo, el servidor mantiene la compatibilidad con las versiones recientes de la CLI durante una ventana definida.

## Ventana de soporte {#support-window}

El servidor de Tuist admite versiones de la CLI desde la **últimos 3 meses**. Dentro de esa ventana, el servidor mantiene la compatibilidad con versiones anteriores: cualquier CLI publicado en los últimos 3 meses sigue compilando, usando la caché y ejecutando tests contra el servidor, y puedes actualizar el CLI a tu propio ritmo sin que un cambio en el servidor te cause problemas.

La CLI sigue [versionado semántico](https://semver.org). Cualquier versión publicada en los últimos 3 meses es compatible.

## Fuera de la ventana {#outside-the-window}

Las versiones de la CLI anteriores a la ventana de soporte se consideran obsoletas. El servidor sigue respondiendo, pero:

- Las nuevas funcionalidades del servidor pueden no funcionar con esa versión.
- Los comandos respaldados por el servidor pueden mostrar una advertencia pidiéndote que actualices.

El comportamiento en versiones obsoletas no está garantizado. Si estás usando una, actualiza a una versión dentro de la ventana de soporte.

## Cómo cumplimos la promesa {#how-we-keep-the-promise}

La compatibilidad con versiones anteriores se verifica, no se asume. Cada despliegue del servidor ejecuta una prueba de aceptación automatizada contra la **versión de la CLI más antigua que sigue dentro de la ventana de soporte**, que actualmente `{{minimum_supported_cli_version}}`, probando la ruta de extracción de la caché de extremo a extremo. Si un cambio rompiera esa versión, el despliegue se bloquea antes de llegar a producción. Esto se ejecuta junto con los tests contra la CLI más reciente, por lo que una regresión para clientes antiguos se detecta de la misma manera que una regresión para la versión más reciente.

## Recomendación {#recommendation}

Actualiza la CLI al menos una vez cada 3 meses para mantenerte dentro de la ventana de soporte. Fijar la versión de la CLI en el CI y actualizarla con una cadencia regular mantiene a tu equipo en una versión consistente y compatible.
