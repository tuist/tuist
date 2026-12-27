---
{
  "title": "Previews de Bazel",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Publica apps de Android, apps de Apple y herramientas de línea de comandos como previews desde Bazel."
}
---
# Previews de Bazel

Publica APK de Android, apps para el simulador de Apple y de macOS, y herramientas de línea de comandos desde tus targets de Bazel existentes. Añade un target de preview para cada artefacto que quieras compartir; tus compilaciones ordinarias permanecen sin cambios.

## Configuración

Añade [`rules_tuist` del repositorio de Tuist](https://github.com/tuist/tuist/tree/main/bazel) a `MODULE.bazel`, fijando el commit que quieras usar:

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

Mantén tus targets de aplicación, SDK nativos y configuración de firma existentes. Bazel proporciona las herramientas de publicación.

Inicia sesión directamente desde Bazel:

```bash
bazel run @rules_tuist//:login
```

Esto comparte las credenciales con la CLI de Tuist y el plugin de Gradle; también funciona si ya has iniciado sesión. En CI, usa `TUIST_TOKEN` o ejecuta el target de login con la <.localized_link href="/guides/integrations/continuous-integration">autenticación OIDC</.localized_link> de Tuist. Nunca pongas credenciales en archivos BUILD ni en atributos de reglas. Pasa `-- --url https://tuist.example.com` para iniciar sesión en una instancia autohospedada.

Carga solo el adaptador que necesites en tu `BUILD.bazel`:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

Para aplicaciones de Apple:

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

Para targets ejecutables como `cc_binary`:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

El preview ejecutable incluye los archivos de runtime declarados en el target. Declara las librerías y recursos que necesita tu herramienta en su target de Bazel, y usa rutas que funcionen fuera de tu directorio de compilación.

## Compilar y publicar

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

Reemplaza las etiquetas de plataforma de aplicación y simulador con las tuyas. Pasa `--url` para un origen de Tuist autoalojado y `--revision` para asociar un commit de Git.

Pasa `--publish --project account/project` para compartir una compilación exitosa. Sin `--publish`, o con `--no-publish`, no se sube nada ni se requiere inicio de sesión. El `bazel build` ordinario nunca publica, ni siquiera en los aciertos de caché. `tuist bazel setup` habilita la caché y los análisis, no la publicación.

## Outputs compatibles

- **Android:** APK de aplicación firmados, incluyendo compilaciones de depuración. Instala las build-tools y command-line tools del SDK de Android, y configura `ANDROID_HOME` o `ANDROID_SDK_ROOT`. Los APK de test y los Android App Bundles no son compatibles.
- **Apple:** aplicaciones para el simulador y macOS firmadas ad-hoc, compiladas y verificadas en macOS. Las compilaciones para dispositivos físicos, frameworks, extensiones y tests no son compatibles. Usa el output de archive en lugar de los tree archives experimentales.
- **Herramientas de línea de comandos:** ejecutables de macOS o Linux para arm64 o x86_64, incluyendo binarios universales de macOS. Los scripts requieren un shebang y un intérprete en el sistema del destinatario. Declara las dependencias de runtime en tu target; Tuist no instala librerías faltantes ni runtimes de lenguajes.

## Reutilización de caché, fallos y retención

Repetir la misma publicación reutiliza el preview existente sin subirlo de nuevo, incluso cuando Bazel restaura la compilación desde la caché. Cambiar el output, el track o la revisión crea una nueva publicación. Un fallo de subida falla el comando; puedes volver a ejecutarlo para comprobar si la publicación se completó antes de intentarlo de nuevo.

El comando enlaza a los previews de tu proyecto, donde el procesamiento puede tardar un momento. Los previews usan la visibilidad por defecto del proyecto.

Las publicaciones de artefactos expiran después de 30 días en Tuist alojado. Las instancias autoalojadas usan `TUIST_APP_PREVIEW_RETENTION_DAYS`; dejarlo sin configurar desactiva la expiración para esta familia. Los registros de publicación expirados no pueden reactivarse repitiendo la misma intención.

Consulta <.localized_link href="/guides/features/previews#run-a-preview">Ejecutar un preview</.localized_link> para ejecutar compilaciones publicadas, acceso, tracks y badges de README.

## Previews de Apple

Para los previews del simulador de Apple y macOS, consulta las <.localized_link href="/guides/features/previews/run/macos">instrucciones de la app complementaria de Tuist para macOS</.localized_link>. Esto no cambia los requisitos de elegibilidad de aplicación ni de firma de Bazel.

## Flujos de trabajo relacionados {#publish-from-once}

Las integraciones existentes de Struo tienen una <.localized_link href="/guides/features/previews/struo">guía de publicación de artefactos</.localized_link>. Ambos flujos de trabajo mantienen la publicación separada de la ejecución del grafo en caché.
