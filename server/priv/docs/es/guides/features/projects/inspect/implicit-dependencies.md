---
{
  "title": "Importaciones implícitas",
  "titleTemplate": ":title · Inspección · Proyectos · Funcionalidades · Guías · Tuist",
  "description": "Aprende a usar Tuist para encontrar importaciones implícitas."
}
---
# Importaciones implícitas {#implicit-imports}

Para aliviar la complejidad de mantener un grafo de proyectos de Xcode con proyectos de Xcode en bruto, Apple diseñó el sistema de compilación de forma que permite definir las dependencias de manera implícita. Esto significa que un producto, por ejemplo una app, puede depender de un framework, incluso sin declarar la dependencia de forma explícita. A pequeña escala, esto está bien, pero a medida que el grafo del proyecto crece en complejidad, esta naturaleza implícita puede manifestarse en compilaciones incrementales poco fiables o en funcionalidades del editor como las previsualizaciones o el autocompletado de código.

El problema es que no puedes evitar que se produzcan dependencias implícitas. Cualquier desarrollador puede añadir una sentencia `import` a su código Swift y se creará la dependencia implícita. Aquí es donde entra Tuist. Tuist proporciona un comando para inspeccionar las dependencias implícitas mediante el análisis estático del código de tu proyecto. El siguiente comando mostrará las dependencias implícitas de tu proyecto:

```bash
tuist inspect dependencies --only implicit
```

Si el comando detecta alguna importación implícita, finaliza con un código de salida distinto de cero.

> [!TIP]
> **Validar en CI**
>
> Te recomendamos encarecidamente ejecutar este comando como parte de tu <.localized_link href="/guides/integrations/continuous-integration">integración continua</.localized_link> cada vez que se suba código nuevo al repositorio.


> [!WARNING]
> **No se detectan todos los casos implícitos**
>
> Como Tuist se basa en el análisis estático de código para detectar dependencias implícitas, es posible que no detecte todos los casos. Por ejemplo, Tuist no puede entender las importaciones condicionales a través de directivas del compilador en el código.

