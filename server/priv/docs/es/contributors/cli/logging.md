---
{
  "title": "Logging",
  "titleTemplate": ":title · CLI · Colaboradores · Tuist",
  "description": "Cómo funciona el logging en la CLI de Tuist y directrices para los colaboradores."
}
---
# Logging {#logging}

La CLI adopta la [swift-log](https://github.com/apple/swift-log) interfaz de logging. El paquete abstrae los detalles de implementación del logging, lo que permite que la CLI sea agnóstica al backend de logging. El logger se inyecta como dependencia mediante task locals y se puede acceder a él desde cualquier lugar usando:

```bash
Logger.current
```

> [!NOTE]
> Las task locals no propagan el valor al usar `Dispatch` o tareas desvinculadas, por lo que si las usas, tendrás que obtenerlo y pasarlo a la operación asíncrona.


## Qué registrar {#what-to-log}

Los logs no son la interfaz de la CLI. Son una herramienta para diagnosticar problemas cuando surgen.
Por lo tanto, cuanta más información proporciones, mejor.
Al crear nuevas funcionalidades, ponte en el lugar de un desarrollador que se encuentra con un comportamiento inesperado y piensa qué información le sería útil.
Asegúrate de usar el [nivel de log](https://www.swift.org/documentation/server/guides/libraries/log-levels.html) correcto. De lo contrario, los desarrolladores no podrán filtrar el ruido.
