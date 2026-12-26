## Gestión de tests inestables {#managing-flaky-tests}

Abre <.localized_link href="/guides/features/automations#individual-tests">Automations</.localized_link> en la barra lateral de tu organización y filtra por proyecto para encontrar su regla de detección. Comprueba **dónde** antes de editar: los cambios se aplican a todos los proyectos que abarca la regla.

### Limpieza automática {#automatic-clearing}

La detección y la limpieza se ejecutan a través de una **alerta de automatización** en el proyecto. Cada proyecto tiene una automatización predeterminada de "Detección de tests inestables" cuyo *disparador* marca un test como inestable y cuya *recuperación* elimina la marca una vez que el test ha pasado la ventana de recuperación configurada (por defecto, **14 días**) sin volver a activarse. Edítala en **Automations** para cambiar la ventana de recuperación, modificar las acciones de recuperación (por ejemplo, liberar también el test de la cuarentena) o desactivar la recuperación por completo, de modo que los tests permanezcan marcados como inestables hasta que los quites manualmente.

### Gestión manual {#manual-management}

También puedes marcar o desmarcar tests como inestables manualmente desde la página de detalles del caso de test. Esto es útil cuando:
- Quieres reconocer un test inestable conocido mientras trabajas en su corrección
- Un test se marcó incorrectamente debido a problemas de infraestructura
