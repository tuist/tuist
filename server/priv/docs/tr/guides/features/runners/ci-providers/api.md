---
{
  "title": "API",
  "titleTemplate": ":title · CI sağlayıcıları · Runner'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Kendi git forgenizden veya orkestratörünüzden Tuist Runner'larında iş çalıştırın: tek bir API isteğiyle bir iş oluşturun ve webhook'larla takip edin."
}
---
# API {#api}

Kendi runner protokolü olmayan git forgları, birleştirme kuyrukları ve ajan orkestratörleri, işleri doğrudan Tuist Runner'larında çalıştırabilir. Tek bir istekle bir iş oluşturursunuz, seçtiğiniz <.localized_link href="/guides/features/runners/profiles">profile</.localized_link> sahip bir Tuist makinesi commit'i çeker ve betiğinizi çalıştırır; Tuist da sonucu webhook uç noktanıza bildirir.

## Bir iş çalıştırma {#run-a-job}

1. **Hesap belirteci oluşturma** `account:runners:write` kapsamıyla:

   ```bash
   tuist account tokens create my-org --scopes account:runners:write --name forge
   ```

2. **İşi oluşturun.** Tipik bir çağırıcı bunu, makinenin depoyu klonlamasına olanak tanıyan kısa ömürlü bir belirteçle push kancasından yapar:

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

   Yanıt, `workflow_job_id` değerine sahip iştir. Şurada görünür: **Runner'lar** bölümünde anında görünür ve profildeki bir makine boşaldığı anda başlar. Hazır makineler genellikle onu saniyeler içinde başlatır.

3. **İşi takip etme** `runner_job.started` ve `runner_job.completed` olaylarına bir <.localized_link href="/guides/integrations/webhooks">webhook uç noktası</.localized_link> abone edin. Tamamlanan olay, işin `conclusion` değerini taşır: `success`, `failure` veya `cancelled` olarak gelir. Ayrıca `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}` uç noktasını yoklayabilir ve `GET /api/accounts/my-org/runners/jobs/{workflow_job_id}/logs` uç noktasından günlüğü okuyabilirsiniz..

## Git forge entegre etme {#integrate-a-git-forge}

Runner protokolü olmayan bir forge, forgun kendisinin bir hizmeti veya kancalarından çağırdığı bir fonksiyon olabilen küçük bir köprü üzerinden bağlanır:

1. **Push sırasında**, forgun push kancası köprüye ulaşır. Köprü kancayı doğrular, commit'in hangi kontrollere ihtiyaç duyduğuna karar verir ve işin zaman aşımından sonra sona erecek şekilde depo için salt okunur bir klon belirteci oluşturur.
2. **Her kontrol için**, köprü, `idempotency_key` değerini `<repository>:<commit>:<check>` olarak ayarlayarak bir iş oluşturur; böylece yeniden teslim edilen bir kanca yeni bir şey oluşturmaz. Döndürülen `workflow_job_id` değerini saklar ve kontrolü forgtaki bekleme durumu olarak işaretleyebilir.
3. **`runner_job.started` ve `runner_job.completed` olaylarında**, köprü, uç noktanın gizli anahtarıyla `Tuist-Signature` başlığını doğrular, kontrolü `workflow_job_id` veya `idempotency_key` ile bulur ve forgun commit durumunu `conclusion` ile günceller. Durumu, Tuist kontrol panelindeki işin sayfasına bağlayabilir.
4. **Bir push bir commit'in yerini aldığında**, köprü, eski commit için oluşturduğu işleri iptal eder.

## İşin çalışma şekli {#how-the-job-runs}

Makine, `commit_sha` değerini HTTPS üzerinden `repository_url` adresinden çeker. Sunucu bir commit'i SHA'sine göre sunmadığında, bunun yerine commit'i içermesi gereken `ref` değerini çeker. `clone_token`, sağlarsanız, yalnızca deponun sunucusuna `Authorization: Bearer <token>` olarak gönderilir. Betiğinize veya iş günlüğüne asla ulaşmaz.

Betik, login shell içinde Bash ile, `set -eo pipefail` ayarlarıyla, checkout'un kök dizininden çalışır. Betik sıfır olmayan bir durumla çıkış yaptığında veya `timeout_minutes` değerini aştığında iş başarısız olur; bu değer varsayılan olarak 60'tır ve en fazla 360 olabilir. Betik, `env` ve `secrets` değerlerinin yanı sıra `CI=true`, `TUIST_JOB_ID`, `TUIST_JOB_NAME`, `TUIST_JOB_REPOSITORY_URL`, `TUIST_JOB_REF`, `TUIST_JOB_COMMIT_SHA` ve checkout yolunu belirten `TUIST_JOB_CHECKOUT`. `secrets` değerleri iş günlüğünde maskelenir.

Eğer betiğiniz deponun kendisini çekiyorsa, örneğin `actions/checkout` çalıştıran bir forge runner ise, `checkout` parametresini `false` olarak ayarlayın. Bu durumda makine hiçbir git işlemi çalıştırmaz: betiğiniz boş bir `TUIST_JOB_CHECKOUT` dizininde başlar ve iş hiçbir [önbelleğe alınmış checkout](#trust)kullanmaz; `cached_checkout` ne derse desin. `repository_url` ve `commit_sha` yine de gereklidir ve betiğiniz bunları görmeye devam eder.

## Yeniden denemeler ve idempotans {#idempotency}

Her işe, ne için olduğunu belirten bir `idempotency_key` verin; örneğin `<repository>:<commit>:<check>`. Hesabınızda daha önce kullanılmış bir anahtara sahip bir istek, yeni bir şey oluşturmadan mevcut işi 201 yerine 200 durumuyla döndürür. Bu, push kancanızın yinelenen iş riski olmadan isteği bir yeniden deneme kuyruğuna aktarmasını sağlar.

Webhook teslimatları, uç noktanız 2xx durumuyla yanıt verene kadar yeniden denenir, bu nedenle bir olay birden fazla kez gelebilir. Tekilleştirmek için zarfın `id` değerini veya olay türüyle birlikte işin `workflow_job_id` değerini kullanın.

## Bir işi iptal etme {#cancel-a-job}

```bash
curl -X POST https://tuist.dev/api/accounts/my-org/runners/jobs/{workflow_job_id}/cancel \
  -H "Authorization: Bearer $TUIST_TOKEN"
```

Hiçbir makinenin başlatmadığı bir iş anında iptal edilir. Çalışan bir iş birkaç saniye içinde durur ve tamamlanma olayı `cancelled` olarak raporlanır. 24 saat içinde hiçbir makinenin başlatmadığı bir iş otomatik olarak iptal edilir.

## Önbelleğe alma ve güven {#trust}

Depoya push yetkisi olan herkes bir işin ne çalıştırdığını değiştirebileceğinden, API işleri güvenilmez olarak değerlendirilir: hesabınızın paylaşılan <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimlerine</.localized_link> veya önbellek imzalama yetkisine erişemezler.

Linux runner'larında, bir iş, runner makinelerinin tuttuğu bir `repository_url` kopyasından checkout yapar, böylece tüm commit yerine o kopyadan bu yana değişenleri çeker. Aynı depoya ait işler bu kopyayı paylaşır ve yalnızca `ref` değeri `refs/heads/<default_branch>` olan bir iş onu günceller, bu nedenle her işle birlikte deponun `default_branch` değerini iletin. `default_branch` olmayan bir iş yine de mevcut bir kopyadan checkout yapar ancak asla yeni bir kopya oluşturmaz veya güncellemez. Makine her zaman `commit_sha` değerini kendisi çeker ve checkout yapar, böylece bir iş talep etmediği kodu asla çalıştırmaz. Sıfırdan klonlamak için `cached_checkout` değerini `false` olarak ayarlayın. Betiğiniz depodan başka bir checkout yaparsa, nesneleri bu kopyadan ödünç alabilir, örneğin `git clone --reference "$TUIST_JOB_CHECKOUT"` ile. Bu yalnızca makine checkout yaptığında çalışır: `checkout` değeri `false` olarak ayarlandığında dizin boş olur ve iş önbelleğe alınmış bir checkout olmadan çalışır. Bir işe ait sırlar, betik ve klon belirteci şifrelenmiş olarak saklanır ve iş tamamlandığında silinir.
