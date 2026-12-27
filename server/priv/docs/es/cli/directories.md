---
{
  "title": "Directorios",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Aprende cómo Tuist organiza sus directorios de configuración, caché y estado."
}
---
# Directorios {#directories}

Tuist organiza sus archivos en varios directorios de tu sistema, siguiendo las [Especificación de directorios base XDG](https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html). Esto proporciona una forma limpia y estándar de gestionar los archivos de configuración, caché y estado.

## Variables de entorno compatibles {#supported-environment-variables}

Tuist admite tanto variables XDG estándar como variantes con prefijo específicas de Tuist. Las variantes específicas de Tuist (con el prefijo `TUIST_`) tienen prioridad, lo que te permite configurar Tuist de forma independiente a otras aplicaciones.

### Directorio de configuración {#configuration-directory}

**Variables de entorno:**
- `TUIST_XDG_CONFIG_HOME` (tiene prioridad)
- `XDG_CONFIG_HOME`

**Por defecto:** `~/.config/tuist`

**Se usa para:**
- Credenciales del servidor (`credentials/{host}.json`)

**Ejemplo:**
```bash
# Set Tuist-specific config directory
export TUIST_XDG_CONFIG_HOME=/custom/config
tuist auth login

# Or use standard XDG variable
export XDG_CONFIG_HOME=/custom/config
tuist auth login
```

### Directorio de caché {#cache-directory}

**Variables de entorno:**
- `TUIST_XDG_CACHE_HOME` (tiene prioridad)
- `XDG_CACHE_HOME`

**Por defecto:** `~/.cache/tuist`

**Se usa para:**
- **Plugins**: Caché de plugins descargados y compilados
- **ProjectDescriptionHelpers**: Helpers de descripción del proyecto compilados
- **Manifiestos**: Archivos de manifiesto en caché
- **Proyectos**: Caché del proyecto de automatización generado
- **EditProjects**: Caché para el comando edit
- **Ejecuciones**: Datos de análisis de ejecuciones de tests y compilaciones
- **Binarios**: Binarios de artefactos de compilación (no compartibles entre entornos)
- **SelectiveTests**: Caché de tests selectivos

**Ejemplo:**
```bash
# Set Tuist-specific cache directory
export TUIST_XDG_CACHE_HOME=/tmp/tuist-cache
tuist cache

# Or use standard XDG variable
export XDG_CACHE_HOME=/tmp/cache
tuist cache
```

### Directorio de estado {#state-directory}

**Variables de entorno:**
- `TUIST_XDG_STATE_HOME` (tiene prioridad)
- `XDG_STATE_HOME`

**Por defecto:** `~/.local/state/tuist`

**Se usa para:**
- **Sesiones**: Logs de sesión y grabaciones de red (`sessions/{uuid}/`)
- **Bloqueos**: Archivos de bloqueo de autenticación (`{handle}.sock`)

**Ejemplo:**
```bash
# Set Tuist-specific state directory
export TUIST_XDG_STATE_HOME=/var/log/tuist
tuist generate

# Or use standard XDG variable
export XDG_STATE_HOME=/var/log
tuist generate
```

## Orden de precedencia {#precedence-order}

Al determinar qué directorio usar, Tuist comprueba las variables de entorno en el siguiente orden:

1. **Variable específica de Tuist** (p. ej., `TUIST_XDG_CONFIG_HOME`)
2. **Variable XDG estándar** (p. ej., `XDG_CONFIG_HOME`)
3. **Ubicación por defecto** (p. ej., `~/.config/tuist`)

Esto te permite:
- Usar variables XDG estándar para organizar todas tus aplicaciones de forma coherente
- Sobrescribir con variables específicas de Tuist cuando necesites ubicaciones diferentes para Tuist
- Confiar en valores por defecto razonables sin necesidad de configuración

## Casos de uso comunes {#common-use-cases}

### Aislar Tuist por proyecto {#isolating-tuist-per-project}

Puede que quieras aislar la caché y el estado de Tuist por proyecto:

```bash
# In your project's .envrc (using direnv)
export TUIST_XDG_CACHE_HOME="$PWD/.tuist/cache"
export TUIST_XDG_STATE_HOME="$PWD/.tuist/state"
export TUIST_XDG_CONFIG_HOME="$PWD/.tuist/config"
```

### Entornos de CI/CD {#ci-cd-environments}

En entornos de CI, puede que quieras usar directorios temporales:

```yaml
# GitHub Actions example
env:
  TUIST_XDG_CACHE_HOME: /tmp/tuist-cache
  TUIST_XDG_STATE_HOME: /tmp/tuist-state

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: tuist generate
      - name: Upload logs
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-logs
          path: /tmp/tuist-state/logs/*.log
```

### Depurar con directorios aislados {#debugging-with-isolated-directories}

Al depurar problemas, puede que quieras partir de cero:

```bash
# Create temporary directories for debugging
export TUIST_XDG_CACHE_HOME=$(mktemp -d)
export TUIST_XDG_STATE_HOME=$(mktemp -d)
export TUIST_XDG_CONFIG_HOME=$(mktemp -d)

# Run Tuist commands
tuist generate

# Clean up when done
rm -rf $TUIST_XDG_CACHE_HOME $TUIST_XDG_STATE_HOME $TUIST_XDG_CONFIG_HOME
```
