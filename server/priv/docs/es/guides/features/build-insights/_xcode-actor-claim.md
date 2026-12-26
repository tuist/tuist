## Reclamar actor del informe {#report-actor-claim}

Las solicitudes de creación de informes incluyen el opcional `x-tuist-actor-id` header solo cuando configuras explícitamente `TUIST_ACTOR_ID` a una etiqueta con alcance de organización, por ejemplo `TUIST_ACTOR_ID=employee-123 tuist inspect build`. No se envía ninguna etiqueta por defecto y Tuist no detecta los nombres de usuario del sistema operativo. Un  `TUIST_ACTOR_ID` omite el identificador reportado, pero no elimina la identidad verificada basada en credenciales. Los identificadores deben tener entre 1 y 128 bytes de ASCII imprimible sin espacios; las anulaciones no válidas se omiten sin volver al valor predeterminado. Si un proxy personalizado rechaza headers desconocidos, puedes desactivarlo con la anulación de entorno vacía.

Las credenciales individuales verificadas tienen prioridad; de lo contrario, los identificadores reportados por el cliente se muestran como **No verificado** y nunca otorgan permisos ni se vinculan automáticamente a usuarios. Los identificadores son visibles para cualquiera que pueda ver los informes del proyecto, incluidos los espectadores públicos cuando el proyecto es público, y se incluyen en las exportaciones de datos, por lo que no debes incluir secretos. Esto se aplica a los informes de compilación, tests y eventos de comandos. Los servidores antiguos ignoran el header opcional y los servidores nuevos aceptan clientes antiguos sin él. Los nuevos informes de token compartido sin identificador muestran **Desconocido**, en lugar de la organización que los publica; los informes históricos conservan su atribución anterior. Los listados de compilación y tests distinguen a los usuarios verificados de los identificadores reportados no verificados. La autenticación sigue siendo obligatoria, a menos que la instancia autoalojada habilite explícitamente los informes sin credenciales y el cliente descubra esa política.

### Acciones posteriores del esquema {#actor-claim-post-actions}

Los reclamos de actor están desactivados por defecto. Para configurar uno para una acción posterior del esquema, establece `TUIST_ACTOR_ID` en ese script en lugar de depender de las exportaciones del shell. Xcode lanzado desde el Dock no hereda variables de `~/.zshrc`. Para suprimir explícitamente un reclamo configurado con Homebrew, usa:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export TUIST_ACTOR_ID=""
tuist inspect build
```

Con Mise, anula el valor después de que Mise cargue su entorno:

```sh
$HOME/.local/bin/mise x -C "$SRCROOT" -- env TUIST_ACTOR_ID="" tuist inspect build
```

Usa una etiqueta explícita en lugar del valor vacío para activarlo.
