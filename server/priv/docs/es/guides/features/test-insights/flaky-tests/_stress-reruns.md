### Cuántas veces se reejecuta cada test {#stress-reruns}

Depende de cuánto tardó el caso de test en la primera ejecución:

| Primera ejecución | Reejecuciones |
| --- | --- |
| Hasta 5s | 10 |
| Hasta 10s | 5 |
| Hasta 30s | 3 |
| Hasta 5min | 2 |
| Más de 5min | No se reejecuta |

La ejecución se detiene al llegar a 200 casos de test o 10 minutos, lo que ocurra primero, e indica qué límite alcanzó.
