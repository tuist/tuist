---
{
  "title": "API",
  "titleTemplate": ":title · Proveedores de CI · Runners · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta trabajos en Tuist Runners desde tu propio git forge u orquestador: crea un trabajo con una sola petición a la API y haz un seguimiento con webhooks."
}
---
# API {#api}

Los git forges, las colas de merge y los orquestadores de agentes que no tienen un protocolo de runner propio pueden ejecutar trabajos en Tuist Runners directamente. Creas un trabajo con una sola petición, una máquina de Tuist con el <.localized_link href="/guides/features/runners/profiles">perfil</.localized_link> que elijas hace checkout del commit y ejecuta tu script, y Tuist reporta el resultado a tu endpoint de webhook.

## Ejecutar un trabajo {#run-a-job}

1. **Crear un token de cuenta** con el scope `account:runners:write`:

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **Crea el trabajo.** Un llamador típico hace esto desde su push hook, con un token de corta duración que permite a la máquina clonar el repositorio:

   ```bash
   curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs \
     -H "Authorization: Bearer $TUIST_TOKEN" \
     -H "Content-Type: application/json" \
     -d '{
       "profile": "tuist-macos",
       "repository_url": "https://git.example.com/acme/app.git",
       "clone_token": "<short-lived token>",
       "commit_sha": "4f1c2d0e9b8a7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
       "ref": "refs/heads/main",
       "default_branch": "main",
       "name": "test",
       "script": "mise install\nmise run test",
       "secrets": { "SIGNING_KEY": "..." },
       "timeout_minutes": 30,
       "idempotency_key": "acme/app:4f1c2d0e:test"
     }'
   ```

   La respuesta es el trabajo, con su `workflow_job_id`. Aparece en la **Runners** sección de tu dashboard de Tuist de inmediato y comienza en cuanto una máquina del perfil está libre. Las máquinas en caliente suelen iniciarlo en cuestión de segundos.

3. **Haz un seguimiento del trabajo.** Suscribe un <.localized_link href="/guides/integrations/webhooks">endpoint de webhook</.localized_link> a `runner_job.started` y `runner_job.completed`. El evento completed lleva la `conclusion` del trabajo: `success`, `failure` o `cancelled`. También puedes hacer polling a `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` y leer el log desde `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs`.

## Integrar un git forge {#integrate-a-git-forge}

Un forge sin protocolo de runner se conecta a través de un pequeño bridge, que puede ser un servicio del propio forge o una función que llama desde sus hooks:

1. **En el push**, el push hook del forge llega al bridge. El bridge verifica el hook, decide qué checks necesita el commit y genera un token de clonación de solo lectura para el repositorio que expira tras el timeout del trabajo.
2. **Para cada check**, el bridge crea un trabajo con `idempotency_key` establecido en `<repository>:<commit>:<check>`, de modo que un hook reenviado no crea nada nuevo. Almacena el `workflow_job_id` devuelto y puede marcar el check como pendiente en el forge.
3. **En `runner_job.started` y `runner_job.completed`**, el bridge verifica la cabecera `Tuist-Signature` con el secreto del endpoint, busca el check por `workflow_job_id` o `idempotency_key` y actualiza el estado del commit del forge con la `conclusion`. Puede vincular el estado a la página del trabajo en el dashboard de Tuist.
4. **Cuando un push reemplaza un commit**, el bridge cancela los trabajos que creó para el commit anterior.

## Cómo se ejecuta el trabajo {#how-the-job-runs}

La máquina obtiene `commit_sha` de `repository_url` a través de HTTPS. Cuando el servidor no sirve un commit por su SHA, obtiene `ref` en su lugar, que debe contener el commit. El `clone_token`, si proporcionas uno, se envía como `Authorization: Bearer <token>` únicamente al host del repositorio. Nunca llega a tu script ni al log del trabajo.

Tu script se ejecuta con Bash en una login shell, con `set -eo pipefail`, desde la raíz del checkout. El trabajo falla cuando el script termina con un estado distinto de cero o se ejecuta más allá de `timeout_minutes`, que por defecto es 60 y puede ser de hasta 360. Además de tus `env` y `secrets`, el script ve `CI=true`, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA`, y `TUIST_JOB_CHECKOUT`, la ruta del checkout. Los valores de `secrets` se enmascaran en el log del job.

Si tu script hace el checkout del repositorio por sí mismo, como un runner de forge que ejecuta `actions/checkout`, establece `checkout` en `false`. La máquina no ejecutará git en absoluto: tu script comienza en un directorio `TUIST_JOB_CHECKOUT` vacío y el trabajo no utiliza [ningún checkout en caché](#trust), independientemente de lo que diga `cached_checkout`. `repository_url` y `commit_sha` siguen siendo obligatorios, y tu script los sigue viendo.

## Reintentos e idempotencia {#idempotency}

Asigna a cada trabajo un `idempotency_key` que nombre su propósito, como `<repository>:<commit>:<check>`. Una petición con una clave ya usada en tu cuenta devuelve el trabajo existente, con estado 200 en lugar de 201, y no crea nada. Esto permite que tu push hook pase la petición a una cola de reintentos sin riesgo de duplicar trabajos.

Las entregas de webhook se reintentan hasta que tu endpoint responde con un estado 2xx, por lo que un evento puede llegar más de una vez. Usa el `id` del envelope o el `workflow_job_id` del trabajo junto con el tipo de evento para deduplicar.

## Cancelar un trabajo {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

Un trabajo que ninguna máquina ha iniciado se cancela inmediatamente. Un trabajo en ejecución se detiene en unos pocos segundos y su evento completed reporta `cancelled`. Un trabajo que ninguna máquina inicia en 24 horas se cancela automáticamente.

## Caché y confianza {#trust}

Cualquiera que pueda hacer push al repositorio puede cambiar lo que ejecuta un job, por lo que los jobs de la API se tratan como no confiables: no obtienen los <.localized_link href="/guides/features/runners/cache-volumes">volúmenes de caché</.localized_link> compartidos de tu cuenta ni su permiso de firma de caché.

En los runners de Linux, un trabajo hace el checkout desde una copia de `repository_url` que las máquinas del runner conservan, por lo que solo obtiene lo que ha cambiado desde esa copia en lugar de todo el commit. Los trabajos de un mismo repositorio comparten la copia, y solo un trabajo cuyo `ref` sea `refs/heads/<default_branch>` la actualiza, así que pasa el `default_branch` del repositorio en cada trabajo. Un trabajo sin `default_branch` sigue haciendo el checkout desde una copia existente, pero nunca crea ni actualiza ninguna. La máquina siempre obtiene y hace el checkout del `commit_sha` por sí misma, por lo que un trabajo nunca ejecuta código que no haya solicitado. Establece `cached_checkout` en `false` para clonar desde cero. Si tu script hace otro checkout del repositorio, puede tomar objetos prestados de este, por ejemplo con `git clone --reference "$TUIST_JOB_CHECKOUT"`. Esto solo funciona cuando la máquina hace el checkout: con `checkout` establecido en `false`, el directorio está vacío y el trabajo se ejecuta sin un checkout en caché. Los secretos, el script y el token de clonación de un trabajo se almacenan cifrados y se eliminan una vez que el trabajo finaliza.
