---
{
  "title": "Revisiones de código",
  "titleTemplate": ":title · Contributors · Tuist",
  "description": "Aprende a contribuir a Tuist revisando código"
}
---
# Revisiones de código {#code-reviews}

Revisar pull requests es un tipo de contribución muy común. Aunque la integración continua (CI) garantiza que el código hace lo que debe, no es suficiente. Hay aspectos de las contribuciones que no se pueden automatizar: el diseño, la estructura y arquitectura del código, la calidad de los tests o las erratas. Las siguientes secciones representan diferentes aspectos del proceso de revisión de código.

## Legibilidad {#readability}

¿El código expresa su intención con claridad? **Si tienes que dedicar mucho tiempo a averiguar qué hace el código, la implementación necesita mejorarse.** Sugiere dividir el código en abstracciones más pequeñas que sean más fáciles de entender. Como alternativa, y como último recurso, puedes añadir un comentario explicando el razonamiento detrás de ello. Pregúntate si podrías entender el código en un futuro próximo sin ningún contexto adicional, como la descripción del pull request.

## Pull requests pequeños {#small-pull-requests}

Los pull requests grandes son difíciles de revisar y es más fácil que se pasen por alto detalles. Si un pull request se vuelve demasiado grande e inmanejable, sugiere al autor que lo divida.

> [!NOTE]
> **Excepciones**
>
> Hay pocos escenarios en los que no sea posible dividir el pull request, como cuando los cambios están estrechamente relacionados y no se pueden separar. En esos casos, el autor debe proporcionar una explicación clara de los cambios y el razonamiento detrás de ellos.


## Consistencia {#consistency}

Es importante que los cambios sean consistentes con el resto del proyecto. Las inconsistencias complican el mantenimiento, por lo que debemos evitarlas. Si existe un enfoque para mostrar mensajes al usuario o reportar errores, debemos ceñirnos a él. Si el autor no está de acuerdo con los estándares del proyecto, sugiérele que abra un issue donde podamos discutirlo más a fondo.

## Tests {#tests}

Los tests permiten cambiar el código con confianza. El código de los pull requests debe estar testeado y todos los tests deben pasar. Un buen test es aquel que produce consistentemente el mismo resultado y que es fácil de entender y mantener. Los revisores pasan la mayor parte del tiempo de la revisión en el código de implementación, pero los tests son igual de importantes porque también son código.

## Breaking changes {#breaking-changes}

Los breaking changes suponen una mala experiencia de usuario para quienes usan Tuist. Las contribuciones deben evitar introducir breaking changes a menos que sea estrictamente necesario. Hay muchas funcionalidades del lenguaje que podemos aprovechar para hacer evolucionar la interfaz de Tuist sin recurrir a un breaking change. Que un cambio sea rupturista o no podría no ser obvio. Un método para verificar si el cambio es rupturista es ejecutar Tuist con los proyectos de prueba del directorio fixtures. Requiere ponernos en el lugar del usuario e imaginar cómo les afectarían los cambios.
