---
{
  "title": "Struo cache",
  "titleTemplate": ":title · Cache · Features · Guides · Tuist",
  "description": "Share Struo action results across developer machines and CI with Tuist's remote cache."
}
---
# Struo cache {#struo-cache}

<a id="once-cache"></a>

Struo can reuse results locally, but a developer's local cache does not reach their teammates or a fresh CI worker. Tuist provides a shared remote cache so matching work only needs to run on one machine.

## Setup {#setup}

Complete <.localized_link href="/guides/get-started/struo-project#connect-the-project">Get started with Struo</.localized_link>, then check the cache binding in the `struo.star` at the root of your repository:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Authenticate with `struo auth login --provider tuist`. No Tuist executable or additional cache plugin is required. The same provider supports [cacheable scripts](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) and [graph targets](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Only work declared cacheable by Struo can be reused. Declare the inputs, outputs, and environment the work depends on; configuring a remote cache does not make an arbitrary command reproducible.

## Verify shared reuse {#verify-shared-reuse}

Run the same cacheable script or graph target on two machines with matching inputs and configuration:

```bash
struo build MyApplication
```

The first machine populates the shared cache. On a second machine whose local cache has not seen that result, a hit and restored outputs confirm remote reuse. Repeating the command on the first machine alone can demonstrate a local hit, not that Tuist supplied the result.

## Inspect cache activity {#inspect-cache-activity}

Open **Struo Cache** in your Tuist project to inspect action-cache hits, transfers, latency, and throughput. Open a run's **Cache** view to inspect its reported action decisions and content-object activity.

Action results and content objects answer different questions: a missing action result means Struo must do the work, while a content-object request transfers an input or output. Do not treat a blob download as an executed action or an action-cache hit.

For the run's action graph and structured errors, see <.localized_link href="/guides/features/build-insights/struo">Struo build insights</.localized_link>.

## Continuous integration {#continuous-integration}

Use `TUIST_TOKEN` or Struo's headless OIDC login, as described in <.localized_link href="/guides/integrations/continuous-integration#struo">Struo on continuous integration</.localized_link>. Keep credentials out of `struo.star`.

The account's <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">cache upload policy</.localized_link> determines who can publish results. A read-only developer can consume CI-produced entries without becoming a cache writer.

See [Struo's Tuist integration](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) for connection retries and troubleshooting. Retries do not make interrupted uploads resumable.
