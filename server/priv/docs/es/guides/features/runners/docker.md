---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · Funcionalidades · Guías · Tuist",
  "description": "Usa Docker en los Runners de Tuist: compila y ejecuta contenedores, trabajos con contenedores, contenedores de servicio, registros privados y la caché de imágenes que conserva las imágenes entre trabajos."
}
---
# Docker {#docker}

Los runners de Linux incluyen Docker listo para usar. Cada trabajo cuenta con su propio demonio de Docker dentro de la máquina virtual del trabajo, y la CLI de `docker`, Buildx y Compose están preinstalados. No necesitas una acción de configuración ni usar `sudo`..

```yaml
jobs:
  build:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - run: docker build -t my-app .
      - run: docker run --rm my-app ./run-checks.sh
```

> [!NOTE]
> **Solo Linux**
>
> Los runners de macOS no proporcionan un demonio de Docker. Usa un <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> de Linux para los trabajos que lo necesiten.

## Ejecutar un trabajo en un contenedor {#running-a-job-in-a-container}

Apunta `container` a la imagen en la que debe ejecutarse tu trabajo. Tuist la descarga y ejecuta cada paso dentro de ella:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    container:
      image: ghcr.io/my-org/android-ci:latest
      credentials:
        username: ${{ github.actor }}
        password: ${{ secrets.GITHUB_TOKEN }}
    steps:
      - uses: actions/checkout@v4
      - run: ./gradlew test
```

## Contenedores de servicios {#service-containers}

`services` funciona de la misma manera que en los runners alojados en GitHub. Los servicios son accesibles en `localhost` en sus puertos asignados:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_PASSWORD: postgres
        ports:
          - 5432:5432
    steps:
      - uses: actions/checkout@v4
      - run: mix test
```

## Registros privados {#private-registries}

Autentícate con la acción de inicio de sesión propia del registro o con `docker login` antes de descargar o subir imágenes:

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

Para un `container` a nivel de trabajo, pasa las mismas credenciales a través de la clave `credentials` en su lugar, como en el ejemplo anterior.

## Caché de imágenes {#image-cache}

En GitHub Actions, cada repositorio mantiene una caché de imágenes de Docker entre trabajos. Un
trabajo comienza con las imágenes y la caché de compilación que los trabajos anteriores del repositorio
extrajeron y compilaron, de modo que los contenedores de trabajo, los contenedores de servicio, `docker pull` y
`docker build` reutilizan capas en lugar de descargarlas o recompilarlas.

La caché se adjunta una vez que un repositorio tiene un trabajo que usó Docker. Ese primer trabajo
comienza vacío, y los trabajos posteriores obtienen la caché. Las pull request de forks nunca obtienen
una.

### Qué trabajos guardan la caché {#which-jobs-save-the-cache}

Solo los trabajos de push, programados y de ejecución manual exitosos en la rama
por defecto del repositorio guardan sus cambios en la caché de imágenes. Cualquier otro trabajo, incluidos
los trabajos de pull request y los trabajos en otras ramas, comienza desde la caché guardada, pero
sus cambios se descartan. Esto es más restrictivo que para
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">volúmenes de caché</.localized_link>:
un trabajo que guarda la caché de imágenes controla el demonio de Docker que la escribe, por lo que
solo se confía en los trabajos de la rama por defecto para cambiar lo que ejecuta cualquier trabajo posterior.

Si el perfil del runner limita qué ramas guardan y desactiva la **Por defecto
rama,**, ningún trabajo guarda la caché de imágenes. Cuando dos trabajos de la rama por defecto terminan
al mismo tiempo, sus imágenes se fusionan en la caché guardada.

### Qué se conserva {#what-carries-over}

Las capas de imagen y la caché de compilación se conservan; las etiquetas no. Al final de cada trabajo,
Tuist elimina las etiquetas de registro de las imágenes en caché y todos los contenedores, volúmenes y
redes. Un trabajo posterior que use una imagen sigue consultando a su registro qué indica la etiqueta
con las credenciales de ese trabajo, y descarga solo las capas que no
tenga ya. Para usar una imagen que compiló un trabajo anterior, compílala de nuevo: con la
caché, los pasos sin cambios provienen de la caché de compilación.

### Límites {#limits}

- La caché guardada de cada repositorio se limita a unos **26 GB**, de los cuales la caché de
  compilación usa como máximo unos **10 GB**. Cuando está más llena, las imágenes menos usadas recientemente
  se eliminan primero.
- Las imágenes que ningún trabajo extrajo, ejecutó o compiló durante **14 días** se eliminan.
- Una caché que ningún trabajo ha usado durante **7 días** expira, y el siguiente trabajo comienza
  vacía.
- Un trabajo puede comenzar con una copia ligeramente más antigua cuando una más nueva aún no ha llegado a su
  runner todavía.

Las cachés de imágenes no cuentan para el almacenamiento de caché facturable. Aparecen como **Imagen
caché** en **Runners → Volúmenes**, donde la **Imágenes** pestaña muestra lo que la caché
contiene y los administradores pueden eliminarla. Para desactivar la caché, edita el perfil del
perfil en **Runners → Perfiles** y desactiva **Caché de imágenes**.

### Compilación de imágenes {#building-images}

Compila con el controlador `docker` por defecto para que las compilaciones usen la caché de imágenes. Ejecuta
`docker build` directamente, o usa `docker/build-push-action` sin
`docker/setup-buildx-action`, o con `driver: docker`:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

La imagen se guarda en el almacén de imágenes del trabajo, por lo que no necesita `load: true`. No
establezcas `cache-from: type=gha` ni `cache-to: type=gha`: el controlador `docker` no
los admite, y la caché de imágenes ya conserva las capas.

`docker/setup-buildx-action` crea un builder `docker-container` por defecto.
Ese builder guarda su caché en un contenedor con un nombre nuevo para cada trabajo, por lo que
comienza vacío cada vez y no usa la caché de imágenes. Úsalo solo cuando
necesites algo de lo que carece el controlador `docker`, como compilaciones multiplataforma, y combínalo
con un registro o la caché `gha`.

Para las descargas de dependencias y las cachés de los compiladores dentro de una compilación, usa la caché de BuildKit
con mounts. Su contenido persiste en la caché de compilación incluso cuando la entrada de un paso
cambia, por lo que cambiar una dependencia no vuelve a descargar el resto:

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

Los cache mounts cuentan para el límite de caché de compilación de 10 GB.

## Descarga de imágenes {#image-pulls}

Las descargas de Docker Hub se sirven a través de una caché de tránsito que opera Tuist, por lo que los trabajos no consumen el límite de velocidad anónimo de Docker Hub. Las imágenes de otros registros se descargan directamente.

Para directorios de dependencias persistentes en trabajos nativos o trabajos en contenedores, consulta la <.localized_link href="/guides/features/runners/cache-volumes">guía de volúmenes de caché</.localized_link>.
