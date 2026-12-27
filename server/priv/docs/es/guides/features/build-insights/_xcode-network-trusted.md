## Informes sin credenciales en una red privada {#network-trusted-publishing}

Un despliegue autoalojado puede permitir a los desarrolladores publicar informes completados sin iniciar sesión. Un operador debe configurar `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` en la instancia y reiniciarla como se describe en la <.localized_link href="/guides/server/self-host/server#network-trusted-access">guía de autoalojamiento</.localized_link>. Esto se aplica a todos los proyectos compatibles; no hay ninguna configuración en el panel. Configura la URL y el proyecto autoalojados en el entorno que utiliza la posacción o el terminal de tu esquema. La CLI descubre automáticamente la política de la instancia cuando no hay credenciales:

```sh
export TUIST_URL="https://tuist.internal.example"
tuist inspect build
# To publish local test results:
tuist inspect test
```

Cuando faltan credenciales de forma genuina, los registros de actividad y los bundles XCResult se analizan localmente y se envían como informes estructurados. No se envía ningún archivo sin procesar, adjunto, carga de cobertura/historial, procesador remoto, referencia de shard ni evidencia de ejecución selectiva. Los informes siguen siendo visibles, pero no pueden actualizar el estado de los casos de test autenticados ni impulsar las automatizaciones de cuarentena o fallos. Los paneles y otros comandos privilegiados siguen requiriendo inicio de sesión. Mantén la integración de caché desactivada a menos que la instancia habilite por separado el acceso a la caché de confianza de red o se aprovisionen credenciales.

Las credenciales presentes siguen estando autenticadas. Las credenciales inválidas, corruptas, en blanco o con una renovación rechazada fallan en modo cerrado y permanecen en el disco, por lo que los comandos posteriores no se vuelven no autenticados de forma silenciosa. Inicia sesión de nuevo o cierra sesión explícitamente como una acción de recuperación deliberada. Actualiza cada réplica del servidor a una versión con capacidad de descubrimiento antes de actualizar los clientes sin credenciales, y configura la URL final del servidor sin redirecciones. Los servidores antiguos sin descubrimiento, las instancias desactivadas y los fallos de descubrimiento siguen requiriendo autenticación. No es necesario activar ninguna opción en el cliente. Establece `TUIST_ACTOR_ID=""` de forma independiente para omitir el claim de actor configurado; la identidad de la credencial verificada no se ve afectada.
