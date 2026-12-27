---
{
  "title": "El coste de la comodidad",
  "titleTemplate": ":title · Projects · Features · Guides · Tuist",
  "description": "Cómo los comportamientos implícitos de Xcode causan problemas y cómo Tuist los previene."
}
---
# El coste de la comodidad {#the-cost-of-convenience}

Diseñar un editor de código que funcione para **proyectos de cualquier tamaño, desde los más pequeños hasta los de gran escala**, es una tarea desafiante.
Muchas herramientas abordan el problema superponiendo capas en su solución y ofreciendo extensibilidad. La capa más baja es muy básica y está cerca del sistema de compilación subyacente, mientras que la capa superior es una abstracción de alto nivel que resulta cómoda de usar, pero menos flexible.
Al hacer esto, logran que lo sencillo sea fácil y que todo lo demás sea posible.

Sin embargo,
**[Apple](https://www.apple.com) decidió tomar un enfoque diferente con Xcode**.
Se desconoce el motivo, pero es probable que optimizar para los desafíos de los proyectos a gran escala nunca haya sido su objetivo.
Sobreinvirtieron en la comodidad para proyectos pequeños,
ofrecieron poca flexibilidad,
y acoplaron fuertemente las herramientas al sistema de compilación subyacente.
Para lograr esta comodidad, proporcionan valores predeterminados sensatos que puedes reemplazar fácilmente,
y añadieron muchos comportamientos implícitos resueltos en tiempo de compilación que son los culpables de muchos problemas a gran escala.

## Lo explícito y la escala {#explicitness-and-scale}

Al trabajar a gran escala, **lo explícito es clave**.
Permite que el sistema de compilación analice y comprenda la estructura y las dependencias del proyecto con antelación,
y realice optimizaciones que de otro modo serían imposibles.
Esta misma cualidad explícita también es clave para garantizar que funcionalidades del editor como [las previews de SwiftUI](https://developer.apple.com/documentation/swiftui/previews-in-xcode) o [las macros de Swift](https://docs.swift.org/swift-book/documentation/the-swift-programming-language/macros/) funcionen de manera fiable y predecible.
Dado que Xcode y los proyectos de Xcode adoptaron lo implícito como una elección de diseño válida para lograr la comodidad,
un principio que Swift Package Manager ha heredado,
las dificultades de usar Xcode también están presentes en Swift Package Manager.

> [!NOTE]
> **El papel de Tuist**
>
> Podríamos resumir el papel de Tuist como el de una herramienta que previene proyectos definidos implícitamente y aprovecha lo explícito para ofrecer una mejor experiencia de desarrollo (por ejemplo, validaciones, optimizaciones). Herramientas como [Bazel](https://bazel.build) van más allá al llevarlo al nivel del sistema de compilación.


Este es un problema que apenas se discute en la comunidad, pero es muy importante.
Mientras trabajamos en Tuist,
hemos observado que muchas organizaciones y desarrolladores piensan que los desafíos actuales a los que se enfrentan se resolverán con [Swift Package Manager](https://www.swift.org/documentation/package-manager/),
pero lo que no se dan cuenta es que, al basarse en los mismos principios,
aunque mitiga los tan conocidos conflictos de Git,
degradan la experiencia del desarrollador en otras áreas y siguen haciendo que los proyectos no sean optimizables.

En las siguientes secciones, veremos algunos ejemplos reales de cómo la implicitud afecta a la experiencia del desarrollador y a la salud del proyecto. La lista no es exhaustiva, pero te dará una buena idea de los desafíos que podrías enfrentar al trabajar con proyectos de Xcode o Swift Packages.

## Cuando la comodidad se interpone en tu camino {#convenience-getting-in-your-way}

### Directorio compartido de productos compilados {#shared-built-products-directory}

Xcode utiliza un directorio dentro del directorio de datos derivados para cada producto.
Dentro de él, almacena los artefactos de compilación, como los binarios compilados, los archivos dSYM y los logs.
Como todos los productos de un proyecto van al mismo directorio,
que por defecto es visible desde otros targets para enlazar,
**puedes terminar con targets que dependen implícitamente unos de otros.**
Aunque esto puede no ser un problema cuando se tienen solo unos pocos targets,
puede manifestarse como compilaciones fallidas difíciles de depurar cuando el proyecto crece.

La consecuencia de esta decisión de diseño es que muchos proyectos se compilan accidentalmente con un grafo que no está bien definido.

> [!TIP]
> **Detección de dependencias implícitas en Tuist**
>
> Tuist proporciona un <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">comando</.localized_link> para detectar dependencias implícitas. Puedes usar el comando para validar en CI que todas tus dependencias son explícitas.


### Buscar dependencias implícitas en los schemes {#find-implicit-dependencies-in-schemes}

Definir y mantener un grafo de dependencias en Xcode se vuelve más difícil a medida que el proyecto crece.
Es difícil porque están codificados en los archivos `.pbxproj` como fases de compilación y configuraciones de compilación,
no hay herramientas para visualizar y trabajar con el grafo,
y los cambios en el grafo (por ejemplo, añadir un nuevo framework dinámico precompilado),
pueden requerir cambios de configuración aguas arriba (por ejemplo, añadir una nueva fase de compilación para copiar el framework en el bundle).

En algún momento, Apple decidió que en lugar de evolucionar el modelo de grafo hacia algo más manejable,
tenía más sentido añadir una opción para resolver las dependencias implícitas en tiempo de compilación.
Esta es, una vez más, una decisión de diseño cuestionable porque puedes terminar con tiempos de compilación más lentos o compilaciones impredecibles.
Por ejemplo, una compilación puede pasar localmente debido a algún estado en los datos derivados,
que actúa como un [singleton](https://en.wikipedia.org/wiki/Singleton_pattern),
pero luego fallar al compilar en CI porque el estado es diferente.

> [!TIP]
> Te recomendamos desactivar esto en los schemes de tu proyecto y usar una herramienta como Tuist que facilite la gestión del grafo de dependencias.


### SwiftUI Previews y librerías o frameworks estáticos {#swiftui-previews-and-static-librariesframeworks}

Algunas funciones del editor como SwiftUI Previews o Swift Macros requieren la compilación del grafo de dependencias desde el archivo que se está editando. Esta integración entre el editor requiere que el sistema de compilación resuelva cualquier implicitud y genere los artefactos correctos necesarios para que esas funciones trabajen. Como puedes imaginar, **cuanto más implícito es el grafo, más desafiante es la tarea para el sistema de compilación**, y por lo tanto no es de extrañar que muchas de estas funciones no funcionen de forma fiable. A menudo escuchamos a desarrolladores que dejaron de usar SwiftUI Previews hace mucho tiempo porque eran demasiado inestables. En su lugar, están usando apps de ejemplo o evitando ciertas cosas, como el uso de librerías estáticas o fases de compilación de scripts, porque hacen que la función falle.

### Librerías fusionables {#mergeable-libraries}

Los frameworks dinámicos, aunque son más flexibles y fáciles de usar, tienen un impacto negativo en el tiempo de inicio de las apps. Por otro lado, las librerías estáticas son más rápidas de iniciar, pero impactan en el tiempo de compilación y son un poco más difíciles de usar, especialmente en escenarios de grafos complejos. *¿No sería genial si pudieras cambiar entre uno y otro dependiendo de la configuración?* Eso es lo que Apple debió pensar cuando decidieron trabajar en las librerías fusionables. Pero una vez más, trasladaron más inferencia en tiempo de compilación al tiempo de compilación. Si razonar sobre un grafo de dependencias es difícil, imagina tener que hacerlo cuando la naturaleza estática o dinámica del target se resolverá en tiempo de compilación basándose en algunas configuraciones de compilación en ciertos targets. Buena suerte haciendo que eso funcione de forma fiable mientras te aseguras de que funciones como SwiftUI Previews no fallen.

**Muchos usuarios llegan a Tuist queriendo usar librerías fusionables y nuestra respuesta siempre es la misma. No necesitas.** Puedes controlar la naturaleza estática o dinámica de tus targets en tiempo de generación, lo que resulta en un proyecto cuyo grafo se conoce antes de la compilación. No hay variables que resolver en tiempo de compilación.

```bash
# The value of TUIST_DYNAMIC can be read from the project {#the-value-of-tuist_dynamic-can-be-read-from-the-project}
# to set the product as static or dynamic based on the value.
TUIST_DYNAMIC=1 tuist generate
```

## Explícito, explícito y explícito {#explicit-explicit-and-explicit}

Si hay un principio no escrito importante que recomendamos a todo desarrollador u organización que quiera escalar su desarrollo con Xcode, es que deben apostar por lo explícito. Y si ser explícito es difícil de gestionar con proyectos de Xcode en bruto, deberían considerar otra alternativa, ya sea [Tuist](https://tuist.dev) o [Bazel](https://bazel.build). **Solo entonces serán posibles la fiabilidad, la predictibilidad y las optimizaciones.**

## Futuro {#future}

Se desconoce si Apple hará algo para evitar todos los problemas mencionados.
Sus continuas decisiones integradas en Xcode y en Swift Package Manager no sugieren que vaya a ser así.
Una vez que permites la configuración implícita como un estado válido,
**es difícil salir de ahí sin introducir cambios incompatibles.**
Volver a los primeros principios y replantear el diseño de las herramientas podría provocar que se rompan muchos proyectos de Xcode que se han compilado por accidente durante años. Imagina el revuelo en la comunidad si eso ocurriera.

Apple se encuentra en una especie de problema del huevo y la gallina.
La facilidad de uso es lo que ayuda a los desarrolladores a empezar rápidamente y a crear más aplicaciones para su ecosistema.
Pero sus decisiones para hacer que la experiencia sea sencilla a esa escala,
están haciendo difícil garantizar que algunas funcionalidades de Xcode funcionen de forma fiable.

Como el futuro es incierto,
intentamos **estar lo más cerca posible de los estándares de la industria y los proyectos de Xcode**.
Evitamos los problemas mencionados,
y aprovechamos el conocimiento que tenemos para ofrecer una mejor experiencia de desarrollo.
Lo ideal sería no tener que recurrir a la generación de proyectos para ello,
pero la falta de extensibilidad de Xcode y de Swift Package Manager lo convierten en la única opción viable.
Y también es una opción segura, porque tendrían que romper los proyectos de Xcode para romper los proyectos de Tuist.

Idealmente, **el sistema de compilación fuera más extensible**,
pero ¿no sería una mala idea tener plugins o extensiones que interactúen con un mundo de configuraciones implícitas?
No parece una buena idea.
Así que parece que necesitaremos herramientas externas como Tuist o [Bazel](https://bazel.build) para ofrecer una mejor experiencia de desarrollo.
O quizás Apple nos sorprenda a todos y haga que Xcode sea más extensible y explícito...

Hasta que eso ocurra, tienes que elegir si quieres abrazar la comodidad de Xcode y asumir la deuda que conlleva, o confiar en nosotros en este camino para ofrecer una mejor experiencia de desarrollo.
No te decepcionaremos.
