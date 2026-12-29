---
{
  "title": "Integración continua",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "Aprende a usar el Registry de Tuist en la integración continua."
}
---
# Integración continua (CI) {#continuous-integration-ci}

El Registry funciona de forma nativa en CI sin necesidad de configurar autenticación adicional. Por defecto, las peticiones no autenticadas tienen un límite de tasa de **1.000 peticiones por minuto** por dirección IP.

Si necesitas un límite de tasa mayor de **20.000 peticiones por minuto**, puedes autenticarte ejecutando `tuist registry login`. Esto requiere que la variable de entorno `TUIST_TOKEN` esté configurada. Puedes crear un token de cuenta siguiendo la <.localized_link href="/guides/server/authentication#account-tokens">guía de autenticación</.localized_link>.

> [!NOTE]
> La configuración del llavero que se detalla a continuación solo es necesaria si usas `tuist registry login` para obtener límites de tasa más altos. En la mayoría de los casos, el límite de tasa no autenticado por defecto es suficiente y puedes omitir esto por completo.
>
> Además, crear un nuevo llavero pre-desbloqueado solo es necesario cuando se usa la integración de paquetes de Xcode.


Como `tuist registry login` almacena las credenciales en un llavero, debes asegurarte de que se pueda acceder al llavero en el entorno de CI. Ten en cuenta que algunos proveedores de CI o herramientas de automatización como [Fastlane](https://fastlane.tools/) ya crean un llavero temporal o proporcionan una forma integrada de crear uno. Sin embargo, también puedes crear uno mediante un paso personalizado con el siguiente código:
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

Asegúrate de que tu llavero por defecto esté creado y desbloqueado _antes_ de ejecutar `tuist registry login`.

## Resolución incremental entre entornos {#incremental-resolution-across-environments}

Las resoluciones limpias o en frío son ligeramente más rápidas con nuestro Registry, y puedes experimentar mejoras aún mayores si conservas las dependencias resueltas entre las compilaciones de CI. Ten en cuenta que, gracias al Registry, el tamaño del directorio que necesitas almacenar y restaurar es mucho menor que sin el Registry, lo que lleva significativamente menos tiempo.
Para almacenar en caché las dependencias al usar la integración de paquetes por defecto de Xcode, la mejor forma es especificar un `clonedSourcePackagesDirPath` personalizado al resolver las dependencias mediante `xcodebuild`. Esto se puede hacer añadiendo lo siguiente a tu archivo `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

Además, necesitarás encontrar la ruta del archivo `Package.resolved`. Puedes obtener la ruta ejecutando `ls **/Package.resolved`. La ruta debería ser similar a `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

Para los paquetes de Swift y la integración basada en XcodeProj, podemos usar el directorio `.build` por defecto, que se encuentra en la raíz del proyecto o en el directorio `Tuist`. Asegúrate de que la ruta sea correcta al configurar tu pipeline.

A continuación se muestra un ejemplo de flujo de trabajo para GitHub Actions para resolver y almacenar en caché las dependencias al usar la integración de paquetes por defecto de Xcode:
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
