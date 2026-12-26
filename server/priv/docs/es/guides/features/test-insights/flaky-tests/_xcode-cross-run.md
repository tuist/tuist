### Detección entre ejecuciones {#cross-run-detection}

Incluso sin reintentos de tests, Tuist puede detectar tests inestables comparando resultados entre distintas ejecuciones de CI en el mismo commit, scheme y destino reportado (nombre del dispositivo, plataforma y versión del SO). Si un test pasa en una ejecución de CI coincidente pero falla en otra, la ejecución fallida se marca como inestable. Esto funciona independientemente de qué resultado llegue primero.

El mismo test puede comportarse de forma consistentemente diferente entre distintos schemes o destinos. Por ejemplo, que pase en iOS 26 y falle en iOS 27 no establece inestabilidad. Los resultados de diferentes schemes, dispositivos, plataformas o versiones del SO no se marcan entre sí como inestables.

Las ejecuciones sin metadatos de destino, o que abarcan varios destinos, se comparan solo entre sí, por lo que las diferencias de entorno entre ellas aún pueden reportarse como inestables. La detección basada en reintentos sigue aplicándose.

Esto es especialmente útil para detectar tests inestables que no fallan con la suficiente consistencia como para ser detectados por los reintentos, pero que aun así causan fallos intermitentes en la CI.
