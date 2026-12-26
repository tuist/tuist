### Activarlo {#enabling-stress-testing}

La puerta está desactivada por defecto. Establece un modo:

- **`report`**: advierte sobre cada caso de test inestable. La ejecución finaliza según su propio resultado.
- **`enforce`**: un caso de test inestable hace que la ejecución falle, con el mismo código de salida que un test fallido.

Empieza con `report` durante un par de semanas para ver qué habría bloqueado `enforce`.
