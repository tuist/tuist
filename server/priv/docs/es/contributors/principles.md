---
{
  "title": "Principios",
  "titleTemplate": ":title · Colaboradores · Tuist",
  "description": "Este documento describe los principios que guían el desarrollo de Tuist."
}
---
# Principios {#principles}

Esta página describe los principios que son pilares para el diseño y desarrollo de Tuist. Evolucionan con el proyecto y están pensados para garantizar un crecimiento sostenible y bien alineado con los cimientos del proyecto.

## Prioriza las convenciones {#default-to-conventions}

Una de las razones por las que existe Tuist es que Xcode carece de convenciones sólidas, lo que da lugar a proyectos complejos difíciles de escalar y mantener. Por ese motivo, Tuist adopta un enfoque diferente al establecer por defecto convenciones sencillas y minuciosamente diseñadas. **Los desarrolladores pueden optar por no seguir las convenciones, pero es una decisión consciente que no resulta natural.**

Por ejemplo, existe una convención para definir dependencias entre targets utilizando la interfaz pública proporcionada. Al hacerlo, Tuist se asegura de que los proyectos se generen con las configuraciones adecuadas para que el linking funcione. Los desarrolladores tienen la opción de definir las dependencias a través de build settings, pero lo harían de forma implícita y, por tanto, romperían funcionalidades de Tuist como `tuist graph` o `tuist cache` que dependen de que se sigan ciertas convenciones.

La razón por la que priorizamos las convenciones es que cuantas más decisiones podamos tomar en nombre de los desarrolladores, más se podrán centrar en crear funcionalidades para sus apps. Cuando nos quedamos sin convenciones, como ocurre en muchos proyectos, tenemos que tomar decisiones que terminan siendo inconsistentes con otras y, como consecuencia, surge una complejidad accidental difícil de gestionar.

## Los manifiestos son la fuente de verdad {#manifests-are-the-source-of-truth}

Tener muchas capas de configuraciones y contratos entre ellas da lugar a una configuración de proyecto difícil de comprender y mantener. Piensa por un segundo en un proyecto medio. La definición del proyecto vive en los `.xcodeproj` directorios, la CLI en scripts (por ejemplo, `Fastfiles`) y la lógica de CI en pipelines. Son tres capas con contratos entre ellas que debemos mantener. *¿Cuántas veces te ha pasado que cambiaste algo en tus proyectos y, una semana después, te diste cuenta de que los scripts de release se habían roto?*

Podemos simplificar esto teniendo una única fuente de verdad: los archivos de manifiesto. Estos archivos proporcionan a Tuist la información que necesita para generar proyectos de Xcode que los desarrolladores pueden usar para editar sus archivos. Además, permite tener comandos estándar para compilar proyectos desde un entorno local o de CI.

**Tuist debe asumir la complejidad y exponer una interfaz sencilla, segura y agradable para describir los proyectos de la forma más explícita posible.**

## Haz explícito lo implícito {#make-the-implicit-explicit}

Xcode admite configuraciones implícitas. Un buen ejemplo de ello es la inferencia de dependencias definidas implícitamente. Aunque lo implícito está bien para proyectos pequeños, donde las configuraciones son sencillas, a medida que los proyectos crecen puede causar lentitud o comportamientos extraños.

Tuist debería proporcionar APIs explícitas para los comportamientos implícitos de Xcode. También debería admitir la definición de implícitos de Xcode, pero implementado de tal manera que fomente que los desarrolladores opten por el enfoque explícito. Admitir los implícitos y las complejidades de Xcode facilita la adopción de Tuist, tras lo cual los equipos pueden tomarse su tiempo para eliminar los implícitos.

La definición de dependencias es un buen ejemplo de ello. Aunque los desarrolladores pueden definir dependencias mediante build settings y fases, Tuist proporciona una API excelente que fomenta su uso.

**Diseñar la API para que sea explícita permite a Tuist ejecutar comprobaciones y optimizaciones en los proyectos que de otro modo no serían posibles.** Además, habilita funcionalidades como `tuist graph`, que exporta una representación del grafo de dependencias, o `tuist cache`Deberíamos tratar cada solicitud para portar funcionalidades de Xcode como una oportunidad para simplificar conceptos con APIs sencillas y explícitas.

> [Mantenlo sencillo]
> Uno de los principales desafíos al escalar proyectos de Xcode viene del hecho de que 


## Xcode expone mucha complejidad a los usuarios. {#keep-it-simple}

Uno de los principales retos al escalar proyectos de Xcode proviene del hecho de que **Xcode es una gran herramienta, pero tantos años de mejoras, nuevas plataformas y lenguajes de programación se reflejan en su superficie, a la que le ha costado mantenerse sencilla.** Debido a esto, los equipos tienen un bus factor alto y solo unas pocas personas en el equipo entienden el proyecto y los errores que lanza el sistema de compilación. Es una mala situación porque el equipo depende de unas pocas personas.

“framework X not found”

Tuist debe aprovechar la oportunidad de mantener las cosas sencillas porque trabajar en cosas simples es divertido y nos motiva. Nadie quiere pasar tiempo intentando depurar un error que ocurre al final del proceso de compilación, o entendiendo por qué no puede ejecutar la app en sus dispositivos. Xcode delega las tareas en su sistema de compilación subyacente y, en algunos casos, hace un pésimo trabajo traduciendo errores en elementos accionables. ¿Alguna vez has tenido un *Comienza por la experiencia del desarrollador* error y no sabías qué hacer? Imagina si obtuviéramos una lista de posibles causas raíz del bug.

## a menudo empezamos a analizar los problemas desde las soluciones existentes. {#start-from-the-developers-experience}

Parte de la razón por la que hay falta de innovación en torno a Xcode, o dicho de otra forma, no tanta como en otros entornos de programación, es porque **a menudo empezamos a analizar los problemas partiendo de soluciones existentes.** Como consecuencia, la mayoría de las soluciones que encontramos hoy en día giran en torno a las mismas ideas y flujos de trabajo. Aunque es bueno incluir soluciones existentes en la ecuación, no debemos dejar que limiten nuestra creatividad.

Nos gusta pensar como [Tom Preston](https://tom.preston-werner.com/) lo expresa en [este podcast](https://tom.preston-werner.com/): *“Se pueden lograr la mayoría de las cosas; lo que sea que tengas en la cabeza, probablemente puedas hacerlo realidad con código, siempre que sea posible dentro de las limitaciones del universo”.* Si **imaginamos cómo nos gustaría que fuera la experiencia del desarrollador**, Solo es cuestión de tiempo lograrlo; comenzar a analizar los problemas desde la experiencia del desarrollador nos brinda una perspectiva única que nos llevará a soluciones que los usuarios adorarán usar.

Podemos sentirnos tentados a seguir lo que hace todo el mundo, incluso si eso significa conformarnos con las incomodidades de las que todos siguen quejándose. No hagamos eso. ¿Cómo me imagino archivar mi app? ¿Cómo me gustaría que fuera el code signing? ¿Qué procesos puedo ayudar a agilizar con Tuist? Por ejemplo, añadir soporte para [Fastlane](https://fastlane.tools/) es una solución a un problema que primero necesitamos entender. Podemos llegar a la raíz del problema haciendo preguntas de «por qué». Una vez que acotamos de dónde viene la motivación, podemos pensar en cómo Tuist puede ayudarles mejor. Quizás la solución sea integrarse con Fastlane, pero es importante que no descartemos otras soluciones igualmente válidas que podamos poner sobre la mesa antes de hacer concesiones.

## Los errores pueden y van a ocurrir {#errors-can-and-will-happen}

Los desarrolladores tenemos la tentación inherente de ignorar que los errores pueden ocurrir. Como resultado, diseñamos y probamos el software considerando solo el escenario ideal.

Swift, su sistema de tipos y un código bien arquitectado pueden ayudar a prevenir algunos errores, pero no todos, porque algunos están fuera de nuestro control. No podemos asumir que el usuario siempre tendrá conexión a internet, o que los comandos del sistema se ejecutarán con éxito. Los entornos en los que se ejecuta Tuist no son sandboxes que controlemos, por lo que debemos hacer un esfuerzo por entender cómo pueden cambiar y afectar a Tuist.

Los errores mal gestionados resultan en una mala experiencia de usuario, y los usuarios podrían perder la confianza en el proyecto. Queremos que los usuarios disfruten de cada detalle de Tuist, incluso de la forma en que les presentamos los errores.

Debemos ponernos en el lugar de los usuarios e imaginar qué esperaríamos que nos dijera el error. Si el lenguaje de programación es el canal de comunicación a través del cual se propagan los errores, y los usuarios son el destino de los errores, deberían estar escritos en el mismo idioma que habla el objetivo (los usuarios). Deberían incluir información suficiente para saber qué ocurrió y ocultar la información que no sea relevante. Además, deberían ser accionables indicando a los usuarios qué pasos pueden seguir para recuperarse de ellos.

Y por último, pero no menos importante, nuestros casos de test deben contemplar escenarios de fallo. No solo aseguran que estamos gestionando los errores como deberíamos, sino que evitan que futuros desarrolladores rompan esa lógica.
