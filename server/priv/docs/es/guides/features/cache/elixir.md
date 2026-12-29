---
title: Caché de Elixir
titleTemplate: ":title · Caché · Guías · Tuist"
description: Habilita la caché de dependencias para tu proyecto de Elixir y sigue usando Mix.
---

# Caché de Elixir

Tuist reutiliza las dependencias compiladas localmente y en las compilaciones de CI. Habilítalo una vez,
luego sigue usando `mix compile` y `mix test`.

## Configuración

Sigue <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Comienza con Elixir</.localized_link> una vez. La configuración compartida habilita la caché de dependencias junto con el análisis de compilaciones y tests; no se necesita configuración adicional de caché.

`cache: true` selecciona automáticamente las dependencias de Hex y Git compatibles; no
necesitas listarlas. La compilación nativa/personalizada y las dependencias locales continúan
a través de Mix con normalidad. Los archivos fuente de tu aplicación no se almacenan en caché.

## Compila como siempre

```sh
mix compile
mix test
```

Cuando una dependencia necesita compilación, Tuist comprueba la caché local y luego la caché remota
compartida. Un fallo de caché compila con normalidad y almacena el resultado para futuras compilaciones.
Las dependencias seleccionadas y compatibles que Mix considera actualizadas cuentan como aciertos
locales cuando sus salidas compiladas están presentes y son válidas; no se necesita
ninguna búsqueda en caché. Si la autenticación o la caché no están disponibles, Mix sigue compilando con normalidad.

## Consulta tus aciertos de caché

Abre **Mix Cache** en el panel de tu proyecto para ver las tasas de aciertos, transferencias y
compilaciones recientes. Selecciona la pestaña **Mix cache** de una compilación para ver qué tareas tuvieron aciertos o fallos.
**CAS Outputs** muestra las descargas y subidas remotas reales; los aciertos locales no crean
registros de transferencia remota. Reutilizar salidas ya actualizadas contribuye a la tasa de aciertos
pero no genera bytes de transferencia, latencia de restauración ni tiempo estimado ahorrado.

Para probar una restauración, limpia la salida compilada de una dependencia compatible y compila de nuevo:

```sh
mix deps.clean nimble_options --build
mix compile
```

Reemplaza `nimble_options` con una dependencia que use tu proyecto que ya haya
poblado la caché. Mantén el mismo entorno de Mix y la configuración del compilador.

## Personaliza solo cuando sea necesario

La mayoría de los proyectos pueden mantener `cache: true`. Usa una lista de palabras clave para las excepciones:

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **Entradas adicionales en tiempo de compilación:** declara archivos externos con `inputs: ["schemas"]`
  y variables de entorno con `env: ["COMPILER_OPTION"]`.
- **Solo local:** set `remote: false`.
- **Sin cargas remotas:** set `upload: false`. Los permisos del servidor siguen controlando el acceso.
- **Desactivar la caché:** set `cache: false`.

> [!IMPORTANTE]
> La compilación puede ejecutar código de Elixir arbitrario. Declara entradas adicionales y
> excluye dependencias cuyo código dependa del tiempo o la red, o cuyos efectos secundarios deban ejecutarse
> en cada compilación. Los artefactos en caché pueden incluir secretos, y los escritores de caché son
> productores de código de confianza: no otorgues credenciales de escritura en caché a trabajos no confiables.

Para la selección de dependencias, la reutilización en distintas rutas de checkout, la resolución de problemas
y los detalles de implementación, consulta
<.localized_link href="/guides/features/cache/elixir-advanced">configuración avanzada de la caché de Elixir</.localized_link>.
