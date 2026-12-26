---
{
  "title": "Imágenes personalizadas",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta trabajos de runners de Linux, sandboxes y sesiones de agentes en tu propia imagen: registra una imagen OCI pública o un Dockerfile, compílalo y selecciónalo en los perfiles y entornos de agentes."
}
---
# Imágenes personalizadas {#custom-images}

Una imagen personalizada sustituye la <.localized_link href="/guides/features/runners/images">imagen de Tuist para Linux</.localized_link> por la tuya, para que los trabajos y las sesiones de agentes comiencen con tus toolchains ya instaladas en lugar de instalarlas en cada ejecución. Una imagen sirve para tres lugares:

- **Perfiles de runners de Linux.** Cada trabajo que ejecuta el perfil arranca la imagen.
- **Sandboxes de Linux.** Un sandbox puede arrancar la imagen en lugar de la plantilla predeterminada.
- **Entornos de agentes de Linux.** Las nuevas sesiones de un entorno de Claude, Claude Code o Gemini arrancan la imagen.

> [!NOTE]
> Las imágenes personalizadas están en acceso anticipado. [Contáctanos](mailto:contact@tuist.dev) para habilitarlas en tu cuenta. Gestionarlas requiere ser administrador de la cuenta.

## Registrar una imagen {#register}

Una imagen proviene de una de dos fuentes:

- **Una imagen OCI pública** en `docker.io` o `ghcr.io`, por etiqueta o por digest SHA-256, por ejemplo `ghcr.io/acme/ci:2026-12`. Debe poder descargarse sin credenciales y estar compilada para `linux/amd64`. Tuist resuelve una etiqueta al digest que sirve el registro cuando la registras, de modo que la imagen no cambie cuando la etiqueta se mueva.
- **Un Dockerfile** de hasta 64 KiB. Tuist lo compila en una máquina virtual aislada y guarda el resultado en su propio registro. La compilación no tiene contexto, por lo que `COPY` y `ADD` no pueden leer archivos locales; en su lugar, obtén lo que necesites con `RUN`.

### Requisitos {#requirements}

De cualquier forma, la imagen final necesita lo que Tuist usa para ejecutar trabajos y sesiones:

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` y `resize2fs`
- un usuario y un grupo con el ID 1000
- un `/etc/sudoers` que incluya `/etc/sudoers.d`, tal como lo incluyen las distribuciones

Las imágenes base mínimas carecen de algunas de estas cosas. La imagen estándar `ubuntu:24.04` tiene el usuario, pero no las herramientas, así que este Dockerfile es un buen punto de partida:

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

En una imagen base sin el usuario 1000, añade uno con `RUN useradd --create-home --uid 1000 user`. Cuando falta algo, la compilación falla e indica qué es.

Regístrala desde **Imágenes** en el dashboard de tu cuenta, o desde la CLI:

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

Registrar no descarga ni compila nada. Una cuenta puede tener hasta 20 imágenes.

## Compilarla {#build}

La compilación convierte la imagen en un disco que arrancan los runners y sandboxes. Para un Dockerfile, Tuist primero compila el Dockerfile, reutilizando la caché de compilación de tu cuenta de compilaciones anteriores. Luego, Tuist convierte la imagen sin ejecutar su código.

```bash
tuist runner image build <image-id>
```

Una compilación suele tardar unos minutos. La **Compilaciones** muestra sus compilaciones más recientes con su estado y duración, y la pestaña **Log** muestra en streaming la salida de la compilación del Dockerfile mientras se ejecuta y la guarda cuando termina. Desde la CLI:

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

Una compilación falla cuando el Dockerfile falla, no se puede descargar el origen de forma anónima, a la imagen le falta algo de los <.localized_link href="/guides/features/runners/custom-images#requirements">requisitos</.localized_link>, o es mayor de 8 GiB. El resumen de la compilación muestra el motivo.

## Usarla {#use}

Selecciona una imagen convertida en estos lugares:

- **En un perfil de runner de Linux**, en el campo **Imagen** , o con `tuist runner profile update <profile> --image <image-id>`. Los trabajos que apuntan al perfil arrancan la imagen. `--clear-image` devuelve el perfil a la imagen de Tuist.
- **En un entorno de agente de Linux**, en su fila de la página de integración de Claude o Gemini, o con `tuist sandbox environment update <environment-id> --image <image-id>`. Las nuevas sesiones arrancan la imagen, mientras que las sesiones que ya tienen un sandbox mantienen el suyo. `--clear-image` devuelve el entorno a la plantilla predeterminada. `tuist sandbox environment list` muestra qué imagen arranca cada entorno.

La de la imagen **Resumen** pestaña muestra cuántos trabajos de runner y sandboxes se han iniciado desde ella a lo largo del tiempo, y cuántos perfiles y entornos la utilizan.

## Actualizarla {#update}

Para cambiar una imagen, actualízala en lugar de registrar una nueva. Los perfiles y los entornos seguirán apuntando a ella por nombre e ID:

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

La imagen sigue ejecutando su versión actual mientras se compila la actualización. Una vez que la actualización se convierte, los nuevos trabajos y sesiones la utilizan. Si la actualización falla, nada cambia. La **Versiones** pestaña, o `tuist runner image versions <image-id>`, enumera las versiones que ha ejecutado la imagen y marca la actual.

Si una imagen nunca se convirtió, por ejemplo porque su primera compilación falló, adopta el nuevo origen en su lugar. En el dashboard, usa **Editar** en la imagen para cambiar su Dockerfile y compilar de nuevo.

## Eliminarla {#delete}

Tuist se niega a eliminar una imagen que se está compilando o que utiliza un perfil de runner o un entorno de agente, e indica qué está usando la imagen. Primero quita la imagen de esos elementos y luego elimínala desde el dashboard o con `tuist runner image delete <image-id>`. Tuist borra lo que compiló a partir de un Dockerfile de su registro en unas pocas horas.

## API y MCP {#api-and-mcp}

Todo lo anterior también está disponible a través de la [Tuist API](https://tuist.dev/api/docs) en `/api/accounts/{account_handle}/images`, y a través de las herramientas de imágenes de cuenta del <.localized_link href="/guides/features/agentic-coding/mcp">servidor MCP de Tuist</.localized_link>. El campo `used_by` de una imagen enumera los perfiles y entornos que la seleccionan. Para quitar la imagen de un perfil o entorno de agente a través de la API, envía un `account_image_id` vacío.
