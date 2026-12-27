### Por qué los tests en cuarentena pueden aparecer como aprobados {#quarantined-passing}

- **Tests silenciados** siguen ejecutándose. Un test silenciado que falla se registra como **fallido** en la ejecución del caso de test y se marca como inestable; el estado de cada test no se reescribe. Lo que se anula es la **ejecución general de tests**: si todos los casos de test que fallan en la ejecución están silenciados, la ejecución en su conjunto se reporta como aprobada, por lo que los fallos silenciados no rompen el CI.
- **Tests omitidos** no se ejecutan en absoluto, por lo que el panel sigue mostrando el estado de la última ejecución real del test. Esa instantánea puede tener semanas de antigüedad.
