---
{
  "title": "Reporte de incidencias",
  "titleTemplate": ":title · Contributors · Tuist",
  "description": "Aprende a contribuir a Tuist reportando bugs"
}
---
# Reporte de incidencias {#issue-reporting}

Como usuario de Tuist, es posible que te encuentres con bugs o comportamientos inesperados.
Si es así, te animamos a que los reportes para que podamos solucionarlos.

## GitHub issues es nuestra plataforma de incidencias {#github-issues-is-our-ticketing-platform}

Los issues deben reportarse en GitHub como [GitHub issues](https://github.com/tuist/tuist/issues) y no en Slack ni en otras plataformas. GitHub es mejor para rastrear y gestionar issues, está más cerca de la base de código y nos permite seguir el progreso de cada issue. Además, fomenta una descripción detallada del problema, lo que obliga a quien lo reporta a reflexionar sobre él y aportar más contexto.

## El contexto es crucial {#context-is-crucial}

Una incidencia sin suficiente contexto se considerará incompleta y se le pedirá al autor que proporcione contexto adicional. Si no se proporciona, la incidencia se cerrará. Piénsalo de esta manera: cuanto más contexto proporciones, más fácil nos será entender el problema y solucionarlo. Así que, si quieres que tu incidencia se resuelva, proporciona todo el contexto posible. Intenta responder a las siguientes preguntas:

- ¿Qué intentabas hacer?
- ¿Cómo es tu grafo?
- ¿Qué versión de Tuist estás usando?
- ¿Te está bloqueando?

También te pedimos que proporciones un ejemplo mínimo **proyecto reproducible**.

## Proyecto reproducible {#reproducible-project}

### ¿Qué es un proyecto reproducible? {#what-is-a-reproducible-project}

Un proyecto reproducible es un pequeño proyecto de Tuist para demostrar un problema; a menudo, este problema está causado por un bug en Tuist. Tu proyecto reproducible debe contener las funcionalidades mínimas necesarias para demostrar claramente el bug.

### ¿Por qué deberías crear un caso de test reproducible? {#why-should-you-create-a-reproducible-test-case}

Un proyecto reproducible nos permite aislar la causa de un problema, ¡que es el primer paso para solucionarlo! La parte más importante de cualquier reporte de bug es describir los pasos exactos necesarios para reproducirlo.

Un proyecto reproducible es una excelente manera de compartir un entorno específico que causa un bug. Tu proyecto reproducible es la mejor forma de ayudar a las personas que quieren ayudarte.

### Pasos para crear un proyecto reproducible {#steps-to-create-a-reproducible-project}

- Crea un nuevo repositorio de Git.
- Inicializa un proyecto usando `tuist init` en el directorio del repositorio.
- Añade el código necesario para recrear el error que has visto.
- Publica el código (tu cuenta de GitHub es un buen lugar para hacerlo) y luego enlázalo al crear una incidencia.

### Beneficios de los proyectos reproducibles {#benefits-of-reproducible-projects}

- **Superficie más reducida:** Al eliminar todo excepto el error, no tendrás que buscar a fondo para encontrar el bug.
- **No necesitas publicar código confidencial:** Puede que no puedas publicar tu sitio principal (por muchas razones). Recrear una pequeña parte de él como un caso de prueba reproducible te permite demostrar públicamente un problema sin exponer ningún código secreto.
- **Prueba del bug:** A veces, un bug es causado por alguna combinación de configuraciones en tu máquina. Un caso de prueba reproducible permite a los colaboradores descargar tu build y probarlo también en sus máquinas. Esto ayuda a verificar y acotar la causa de un problema.
- **Obtén ayuda para solucionar tu bug:** Si alguien más puede reproducir tu problema, a menudo tendrá buenas posibilidades de solucionarlo. Es casi imposible corregir un bug sin antes poder reproducirlo.
