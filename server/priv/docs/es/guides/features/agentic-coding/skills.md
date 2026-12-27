---
{
  "title": "Habilidades",
  "titleTemplate": ":title · Programación con agentes · Funcionalidades · Guías · Tuist",
  "description": "Habilidades predefinidas que los agentes de programación pueden usar para realizar tareas comunes de Tuist, como la migración de proyectos."
}
---

# Habilidades

Las habilidades son conjuntos de instrucciones predefinidos para realizar tareas complejas de Tuist que requieren múltiples pasos. En lugar de guiar manualmente a un agente a través de un proceso de migración o configuración, instalas una habilidad y dejas que el agente se encargue de ella.

Si tu agente de programación admite plugins, los <.localized_link href="/guides/features/agentic-coding/plugins">plugins de Tuist</.localized_link> instalan estas habilidades y el servidor alojado de Model Context Protocol juntos.

## Habilidades disponibles

| Habilidad | Descripción |
| --- | --- |
| `migrate` | Migra proyectos existentes de Xcode a espacios de trabajo generados por Tuist con validación de compilación y ejecución, mapeo de dependencias externas y listas de verificación para la migración. |
| `generated-projects` | Guía el trabajo diario en espacios de trabajo generados por Tuist: generación, comandos de compilación y tests, y carpetas compilables. |
| `fix-flaky-tests` | Corrige tests inestables analizando patrones de fallo en los análisis de tests de Tuist, identificando las causas raíz y aplicando correcciones específicas. |
| `debug-generated-project` | Depura problemas con proyectos generados por Tuist reproduciendo el escenario, compilando Tuist desde el código fuente cuando es necesario y clasificando si se trata de un error, una configuración incorrecta o algo que requiere la intervención del equipo. |
| `compare-gradle-builds` | Compara dos ejecuciones de compilación de Gradle para identificar regresiones de duración, cambios en la caché y diferencias en los resultados de las tareas. Se puede invocar con ID de compilación, URL del dashboard o nombres de ramas. |

## Instalación {#installation}

La forma recomendada de instalar las habilidades de Tuist es con el [`skills`](https://github.com/vercel-labs/skills) CLI. Detecta tus agentes de programación automáticamente y coloca los `SKILL.md` archivos en la ubicación correcta.

### Instalar todas las habilidades

```bash
npx skills add tuist/agent-skills
```

El prompt interactivo te permite elegir qué habilidades instalar y para qué agentes.

### Instalar una habilidad específica

```bash
npx skills add tuist/agent-skills --skill migrate
```

### Instalar para un agente específico

```bash
npx skills add tuist/agent-skills -a claude-code
```

### Instalar globalmente

Añade el `-g` flag para instalar las habilidades en tu directorio home y que estén disponibles en todos los proyectos:

```bash
npx skills add tuist/agent-skills -g
```

### Actualizar habilidades

```bash
npx skills update
```

### No interactivo (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### Instalación manual {#manual}

Si prefieres no usar el `skills` CLI, puedes descargar `SKILL.md` archivos directamente. Configura las variables para la habilidad que quieras y ejecuta el `curl` comando para tu agente:

```bash
SKILL_NAME=tuist-migrate          # or tuist-generated-projects
SKILL_URL=https://tuist.dev/skills/migrate/SKILL.md  # or .../generated-projects/SKILL.md
```

::: code-group

```bash [Claude Code]
mkdir -p .claude/skills/$SKILL_NAME
curl -o .claude/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Codex]
mkdir -p .codex/skills/$SKILL_NAME
curl -o .codex/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Amp]
mkdir -p .agents/skills/$SKILL_NAME
curl -o .agents/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [OpenCode]
mkdir -p .opencode/skills/$SKILL_NAME
curl -o .opencode/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

:::
