---
{
  "title": "Kendi Sunucunuzda Barındırma",
  "titleTemplate": ":title | Önbellek | Kılavuzlar | Tuist",
  "description": "Tuist önbellek düğümlerini kendi sunucunuzda nasıl barındıracağınızı ve Tuist tarafından barındırılan ağ ile nasıl çoğaltacağınızı öğrenin."
}
---

# Önbelleği Kendi Sunucunuzda Barındırın {#self-host-cache}

Tuist'in önbelleği, bir **düğüm ağı** olarak çalışır ve artefaktları birbirleriyle çoğaltır. Kendi altyapınızda kendi önbellek düğümlerinizi çalıştırarak önbelleği geliştiricilerinizin ve CI ortamlarınızın yanına taşıyabilir, aksi takdirde önbelleğin sağladığı hız avantajını törpüleyecek ağ mesafesini ortadan kaldırabilirsiniz.

Kendi sunucunuzda barındırılan bir düğüm, tek bir konteynerdir (`ghcr.io/tuist/kura`) ve artefaktları yerel diskte depolar; bir eş ağına katıldığında ise dahili eş bağlantı noktası üzerinden ağın geri kalanıyla iletişim kurar. Tuist, **kontrol düzlemi**: rolünü üstlenir: trafiği doğrular, yönetilen önbellek kapasitesini tahsis eder ve kullanımı ölçer. Düğümlerinize asla doğrudan müdahale etmez.

> [!NOTE]
> Önbellek düğümlerini kendi sunucunuzda barındırmak için bir **Enterprise planı**.
>
> Düğümler, barındırılan Tuist sunucusuna (`https://tuist.dev`) veya kendi altyapınızda barındırdığınız bir Tuist sunucusuna bağlanır. Tuist sunucusunu kendi altyapınızda barındırmak ayrı bir sunucu lisansı gerektirir. Ayrıntılar için <.localized_link href="/guides/server/self-host/server">sunucuyu kendi altyapınızda barındırma kılavuzuna</.localized_link>.

## İki topoloji {#topologies}

Kendi sunucunuzda barındırılan düğümleri çalıştırmanın iki yolu vardır ve hangisini kullanacağınız tamamen hesabınızın aynı zamanda bir **Tuist tarafından yönetilen** önbellek bölgesini de çalıştırıp çalıştırmadığına bağlıdır.

### Köprü: Tuist tarafından barındırılan ağ + kendi düğümleriniz {#topology-bridged}

Hesabınız en az bir Tuist tarafından yönetilen önbellek bölgesini çalıştırır ve kendi sunucunuzda barındırılan düğümleriniz **bu ağa katılır**. Düğümlerinize yapılan yazma işlemleri yönetilen ağa sürekli olarak yayılır ve bir düğüm katıldığında yönetilen ağın mevcut önbelleğinden ön ısınma yapar. Bu sayede, koşucularınızın (işlemlerin çoğunu yazanların) yanına düşük gecikmeli bir önbellek yerleşirken, bu yazmalar paylaşılan önbelleği besler. Yönetilen ağın başka bir bölgesinde yazılan yeni artefaktların **sonra** bir düğüme katıldıktan sonra henüz sürekli olarak kendisine geri yayılmadığını unutmayın; bu planlanan bir geliştirmedir.

Paylaşılan ve her zaman açık olan yönetilen önbellekten vazgeçmeden, şirket içi önbelleğin hızından yararlanmak istiyorsanız doğru seçim budur.

### Bağımsız: yalnızca kendi düğümleriniz {#topology-standalone}

Hesabınız **hiç** yönetilen önbellek bölgesi çalıştırmaz. Düğümleriniz altyapınızda kendi yalıtılmış ağını oluşturur. Tuist yine de düğümlerinizin var olduğunu bilir (bu nedenle kullanım ölçülür), ancak **Tuist tarafından yönetilen hiçbir ağla veri alışverişi yapılmaz**, çünkü ortada böyle bir ağ yoktur. Eş üyelik ve çoğaltma işlemleri tamamen kendi düğümleriniz arasında gerçekleşir.

```mermaid
graph LR
  subgraph Bridged
    direction LR
    M[Tuist-managed mesh] <-->|replicate| N1[Your node]
  end
  subgraph Standalone
    direction LR
    N2[Your node] <-->|replicate| N3[Your node]
  end
```

Yapılandırmadaki temel fark, **köprü** topolojisinin **kayıt**, işlemini kullanmasıdır; bu topolojide düğüm açılışta kendi anahtar çiftini oluşturur ve Tuist onun ağ sertifikasını sağlar. Oysa **bağımsız** topolojisinde Tuist tarafından sağlanan bir ağ sertifikası bulunmaz. Tek bir bağımsız düğüm, eş TLS'si devre dışı bırakılarak çalıştırılabilir; çok düğümlü bağımsız bir ağ ise sizin sağladığınız eş TLS materyalini kullanır.

## CLI uç noktasını yapılandırın {#cli-endpoint}

Tuist'in yönetilen önbelleği `https://<account>.cache.tuist.dev`. Kendi altyapınızda barındırılan bir Tuist sunucusunda, CLI önbellek URL'sini sunucunun `TUIST_CACHE_ENDPOINTS` ayarından alır. Bunu ana önbellek sunucunuzun veya yük dengeleyicinizin URL'si olarak ayarlayın. Birden fazla URL içeriyorsa ilki kullanılır.

Özel veya kişisel önbellek düğümlerini **barındırılan Tuist sunucusuna**, bağlarken geliştirici kabuklarında ve CI ortamında açık bir uç nokta yapılandırın:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

Bu geçersiz kılma her iki sunucu türünde de önceliklidir ve kendi altyapınızda barındırılan bir Tuist sunucusu için isteğe bağlıdır. Xcode önbellek arka plan programı için, ayarladıktan sonra `tuist setup cache` komutunu yeniden çalıştırın, böylece LaunchAgent güncellenmiş ortamı alır. Birden fazla düğüm için yük dengeleyicinizi veya DNS yönlendirme adını kullanın.

## Ön koşullar {#prerequisites}


- Docker ve Docker Compose (veya herhangi bir konteyner çalışma zamanı)
- Çalışan bir Tuist sunucusu (barındırılan veya kendi altyapınızda barındırılan)
- Önbellek için disk alanı. Köprülenmiş bir düğüm, hesabın **tüm** ağını ilk katılımda çeker, bu nedenle veri birimini buna göre boyutlandırın.

## Bir kontrol düzlemi istemcisi sağlayın {#control-plane-client}

Bir düğüm, önbellek isteklerinin kimliğini doğrulamak (belirteç introspeksiyonu), panoya rapor vermek ve kullanımı iletmek için bir kontrol düzlemi istemci kimlik bilgisini kullanır. Bu, **değil** kendi altyapınızda barındırılan bir Tuist sunucusunda istemcilerin düğümlerinize nasıl yönlendirildiği (bkz. [İstemciler düğümlerinize nasıl ulaşır](#routing)).

Tamamen kendi altyapınızda barındırılan bir dağıtım için bir **UUID istemci kimliği** ve rastgele bir gizli anahtar oluşturun, ardından aynı çifti Tuist sunucusunda ve her Kura düğümünde yapılandırın:

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

Bu değerleri `KURA_CONTROL_PLANE_CLIENT_ID` ve `KURA_CONTROL_PLANE_CLIENT_SECRET` olarak Tuist sunucu ortamında ayarlayın, ardından aşağıdaki Kura yapılandırmasında aynı değerleri kullanın. Kayıt kalp atışları şunları içerir `KURA_TENANT_ID`, hesabın kalıcı önbellek kimliği, böylece sunucu düğümü hesap yeniden adlandırılsa bile doğru hesaba bağlayabilir.

> [!WARNING]
> İstemci kimliği, bir `kura_` önek içermeyen bir UUID olmalıdır. UUID olmayan kimlikler, belirteç introspeksiyonunun HTTP `400`ile başarısız olmasına neden olur, her iki hizmette de kimlik bilgileri uyuşsa bile.

Barındırılan `tuist.dev` sunucusuna bağlanıyorsanız veya kullanıcı arayüzünden döndürülebilen hesap başına bir kimlik bilgisi istiyorsanız, hesabın **Önbellek** sayfasını açın, **Kimlik bilgisi oluştur**, seçin ve `client_id` ile birlikte tek kullanımlık `secret`kopyalayın. Barındırılan sunucuda, kendi altyapınızda barındırılan bir düğüm için kimlik bilgisi oluşturmak bir Enterprise planı gerektirir.

## Kalıcı kiracıyı seçin {#permanent-tenant}

`KURA_TENANT_ID` , kalıcı bir depolama ve eş kimliğidir ve başlangıçta hesabın orijinal tanıtıcısından türetilir. Hiç yeniden adlandırılmamış bir hesap için mevcut tanıtıcıyla eşleşir. **Hesap yeniden adlandırıldıktan sonra orijinal değerini koru**, aynı mesh'e yedek düğümler veya başka bir düğüm eklerken de dahil. Örneğin, yeniden adlandırmak `original` şuna `renamed` değerini korur `KURA_TENANT_ID=original` her düğümde. Değiştirmek farklı bir nesne anahtarı ad alanı seçer; hesabı yeniden adlandırmak depolanan artefaktları veya eş kimliğini taşımaz.

Yetkilendirmeye sahip bir düğümün de yeni adı öğrenmesi gerekir, aksi takdirde her iki ad altındaki istekleri de reddeder. Bir hesabı yeniden adlandırmadan önce <.localized_link href="/guides/features/cache/self-hosting#authorize-requests">İstekleri yetkilendirme</.localized_link> bölümünü okuyun.

Aşağıdaki örneklerde `<permanent-kura-tenant>` yerine yeni adı değil, kalıcı tenant'ı kullanın. Tenant değerini, doğru yapılandırılmış mevcut bir düğümden veya kayıt işlemi sonucunda döndürülen `tenant_id` değerinden yeniden kullanın. Kendi barındırdığı Tuist sunucusunun yöneticisi, hesabın `kura_tenant_id` veritabanı alanını inceleyebilir. Bu değeri yeniden adlandırılmış bir hesabın URL'sinden tahmin etmeyin.

Geçerli bir dağıtım düzeyinde kontrol düzlemi kimlik bilgisiyle, kayıt ve eş keşfi **409 Conflict** ile `error: "tenant_mismatch"` ve `expected_tenant_id` düğüm kalıcı kiracısından farklı bir geçerli veya saklı tanıtıcı sağlarsa. Düğümü kaydetmezler veya sessizce farklı bir depolama kimliği yerine koymazlar. Geçersiz kimlik bilgileri ve bilinmeyen kiracılar hala **401 Unauthorized** kiracıyı ifşa etmeden döndürür. Bir düğüm zaten farklı bir kiracıyla veri yazdıysa, değiştirmeden önce yapılandırmasını ve depolama geçmişini inceleyin; hata yanıtı bir depolama geçişi gerçekleştirmez.

## İstemciler düğümlerinize nasıl ulaşır {#routing}

Önbellek URL'sini yapılandırın [yukarıda](#cli-endpoint) böylece geliştirici makineleri ve CI düğümlerinize ulaşabilir. Her düğümün adresini ve hazırlık durumunu kontrol panelinde raporlamak için `KURA_REGISTRATION_URL` ve `KURA_ADVERTISED_HTTP_URL` düğümde ayarlayın.

## Köprülenmiş kurulum {#bridged-setup}

Düğüm açılışta kaydolur: yerel olarak bir anahtar çifti oluşturur (özel anahtar altyapınızdan asla çıkmaz), bir sertifika imzalama isteği gönderir ve imzalanmış sertifikasını, hesap CA'sını ve yönetilen mesh'in ağ geçidi adresini alır. **Herhangi bir TLS materyali sağlamazsınız**. Kayıt, onu bağlanan birime yazar.

```yaml
# docker-compose.yml
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"   # HTTP cache: your developers and CI point here
      - "7443:7443"   # mesh peer port
    environment:
      # Enroll and join the managed mesh
      KURA_ENROLL_ON_BOOT: "1"
      KURA_CONTROL_PLANE_URL: "https://tuist.dev"
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_TENANT_ID: "<permanent-kura-tenant>"

      # Report the node’s address and readiness to the dashboard
      KURA_REGISTRATION_URL: "https://tuist.dev/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"   # where your CLI/CI reach the cache
      KURA_NODE_URL: "https://kura.acme.internal:7443"         # this node's peer identity on your network
      KURA_REGION: "office"

      # Ports and storage. KURA_PORT serves both the HTTP cache API and REAPI
      # gRPC (h2c) on one listener. Enrollment writes the TLS files into
      # KURA_INTERNAL_TLS_* on first boot.
      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
      KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"

      # Authenticate the HTTP cache API. The Tuist hook ships in the image at
      # this path; it introspects each token against the control plane using the
      # control-plane client above, so only valid Tuist tokens for this account
      # can read or write. No JWT verifier secret is involved.
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.dev"
    volumes:
      - kura-tls:/tls            # empty; enrollment populates it
      - kura-data:/var/cache/kura
volumes:
  kura-tls: {}
  kura-data: {}
```

Sağladıklarınız: kontrol düzlemi istemcisi, iki adres (`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`) ağınızda ve iki boş yazılabilir birim. Geri kalan her şey (anahtar çifti, sertifika, hesap CA'sı ve yönetilen mesh'in adresi) açılışta otomatik olarak sağlanır.

## Bağımsız kurulum {#standalone-setup}

Yönetilen bir bölge olmadığında Tuist tarafından verilen bir mesh CA'sı yoktur, bu nedenle kayıt geçerli değildir (kayıt uç noktası `503 ca_unavailable`döndürür). Düğüm, belirteç kimlik doğrulaması, kontrol paneli kayıt heartbeat'leri ve kullanım raporlaması için Tuist sunucunuzu kullanır.

```yaml
# docker-compose.yml for a single node connected to a self-hosted Tuist server
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"
      - "7443:7443"
    environment:
      KURA_TENANT_ID: "<permanent-kura-tenant>"
      KURA_NODE_URL: "http://kura-1.acme.internal:7443"
      KURA_PEERS: ""   # single node: disable static peer discovery
      KURA_REGION: "office"

      # Authenticate cache requests against the self-hosted Tuist server.
      # Use the same values configured on the Tuist server, or a per-account
      # credential from the Cache page.
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.acme.internal"

      # Register the client-facing cache URL with the Tuist server.
      KURA_REGISTRATION_URL: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"

      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"
    volumes:
      - kura-data:/var/cache/kura
volumes:
  kura-data: {}
```

Tek bir düğüm için, eş TLS'sini ayarlanmamış bırakın ve `KURA_PEERS` boş bir dizeye ayarlayın.  `KURA_PEERS` Değer ayarlanmamışsa, Kura statik eş keşfini `KURA_NODE_URL` ve düzenli olarak o URL'nin `/_internal/status` uç noktasını kontrol eder. Eş TLS'si devre dışı bırakıldığında, `KURA_NODE_URL` kullanmalıdır `http://` şemasını, düğüm özel bir ağ adı üzerinden erişilebilir olsa bile.

`KURA_CONTROL_PLANE_URL` bu örnekte gerekli değildir çünkü yetkilendirme ve kullanım raporlayıcısı her ikisi de `KURA_AUTH_TUIST_URL` Tuist temel URL'si olarak kullanır. `KURA_ADVERTISED_HTTP_URL` düğümün kontrol panelindeki istemciye yönelik adresini tanımlar. Ayarla `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` Tuist sunucusunda CLI bu adresi önbellek istekleri için kullanacak şekilde ayarlayın.

### Helm ile Kubernetes {#standalone-helm}

Kendi barındırdığınız Tuist sunucunuz Kubernetes üzerinde çalışıyorsa, Kura'yı bağımsız Kura chart'ı ile kurun ve aynı kontrol düzlemi ayarlarını `extraEnv`. Tuist sunucu chart'ı bu Kura chart'ını bir alt chart olarak kurmaz.

Öncelikle, Tuist sunucu chart'ını dağıtım düzeyindeki Kura kimlik bilgisi ile yapılandırın:

```yaml
# tuist-values.yaml
server:
  extraEnv:
    - name: KURA_CONTROL_PLANE_CLIENT_ID
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-id
    - name: KURA_CONTROL_PLANE_CLIENT_SECRET
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-secret
```

Ardından Kura'yı aynı Secret ile aynı ad alanında kurun:

```yaml
# kura-values.yaml
replicaCount: 1

config:
  tenantId: "<permanent-kura-tenant>"
  region: "office"

ingress:
  enabled: true
  className: nginx
  hosts:
    - host: kura.acme.internal
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.acme.internal
      secretName: kura-tls

extraEnv:
  - name: KURA_CONTROL_PLANE_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-id
  - name: KURA_CONTROL_PLANE_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-secret
  - name: KURA_AUTH_ENABLED
    value: "1"
  - name: KURA_AUTH_TUIST_URL
    value: "https://tuist.acme.internal"
  - name: KURA_REGISTRATION_URL
    value: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
  - name: KURA_ADVERTISED_HTTP_URL
    value: "https://kura.acme.internal"
```

```bash
kubectl create namespace tuist
kubectl -n tuist create secret generic kura-control-plane \
  --from-literal=client-id="<client_id>" \
  --from-literal=client-secret="<secret>"

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace tuist \
  -f kura-values.yaml
```

Kura, Tuist sunucusundan farklı bir ad alanında çalışıyorsa, `kura-control-plane` Secret'i her iki ad alanında da oluşturun veya senkronize edin.

Boş bırakın `extension.enabled` imajdaki paketlenmiş Tuist kancasını kullanırken boş; bu chart değeri bir ConfigMap'ten özel bir kanca bağlamak içindir. Chart, `KURA_NODE_URL`, `KURA_PEERS`, headless service, kalıcılık ve probları sizin için oluşturur. ile `replicaCount: 1`, oluşturulan eş URL'si pod'un kendi kalıcı DNS adıdır, bu nedenle küme içinde erişilebilir kalır ve yukarıda açıklanan tek düğüm uyarısını üretmez. Birden fazla kopya için chart, eş listesini StatefulSet DNS'inden oluşturur; `peerTls` ve dahili eş düzleminde mTLS kullanmak istediğinizde bir TLS Secret'ı sağlayın.

Birden fazla bağımsız düğüm çalıştırmak için kendi **eş TLS** bağlanmış `/tls` (düğüm başına bir CA artı bir yaprak sertifika ve anahtarı, düğümlerin birbirine güvenmesi için bir CA'yı paylaşır), geçin `KURA_NODE_URL` şuna `https://...:<KURA_INTERNAL_PORT>`, ve ekleyin `KURA_PEERS`:

```yaml
environment:
  KURA_NODE_URL: "https://kura-1.acme.internal:7443"
  KURA_PEERS: "https://kura-2.acme.internal:7443,https://kura-3.acme.internal:7443"
  KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
  KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
  KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
volumes:
  - ./tls:/tls:ro
```

## Her topolojinin gerektirdikleri {#requirements-summary}

| Sağladığınız | Köprülenmiş | Bağımsız |
|---|---|---|
| Kontrol düzlemi istemcisi (`client_id` / `secret`) | Evet | Evet |
| `KURA_NODE_URL` | Evet | Evet |
| `KURA_ADVERTISED_HTTP_URL` | Evet | Kontrol paneli kaydı için; yönlendirme ayrıdır (aşağıya bakın) |
| CLI'ye yönlendirme | Otomatik (kayıt) | Hazır kayıt heartbeat'lerinden otomatik |
| Veri + geçici birim | Evet | Evet |
| `KURA_ENROLL_ON_BOOT` | Evet | Hayır (döndürür `ca_unavailable`) |
| Eş TLS (`/tls` CA + yaprak) | Hayır, enrollment yazar | Yalnızca çok düğümlü bir mesh için |
| `KURA_PEERS` (eş listesi) | Hayır, enrollment ağ geçidini başlatır | Tek düğüm için boş; birden fazla düğüm için eş URL'leri |

## Gerekli yapılandırma {#required-config}

Bu değişkenler, topolojiden bağımsız olarak her düğümü yapılandırır (eş TLS, aşağıda belirtilen istisnadır):

| Değişken | Açıklama |
|---|---|
| `KURA_TENANT_ID` | Hesabınızın kalıcı Kura kiracısı. Hesabı yeniden adlandırdıktan sonra orijinal değerini koruyun; bkz. [Kalıcı kiracıyı seçin](#permanent-tenant). |
| `KURA_NODE_URL` | Ağınızdaki bu düğümün eş URL'si. |
| `KURA_PEERS` | Statik eş keşif listesi. Tek bağımsız düğüm için boş bir dize olarak ayarlayın; çok düğümlü bir mesh için erişilebilir eş URL'lerini ayarlayın. |
| `KURA_REGION` | Serbest biçimli bir bölge etiketi (örn. `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | Önbellek bağlantı noktası (HTTP önbellek API'si ve REAPI gRPC tek bir dinleyicide birlikte barındırılır) ve mesh eş bağlantı noktası (`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | Disk üzerindeki yapıt depolama ve geçici dizin. |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | Eş TLS dosyaları. Enrollment tarafından yazılır (köprülü) veya sizin tarafınızdan sağlanır (çok düğümlü bağımsız). Tek bir düğüm için gerekmez; bunları atlayın ve bir `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | Telemetri için hizmet adı ve ortam etiketi. |

Köprülü düğümler ek olarak ayarlar `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`, ve kontrol düzlemi istemci kimlik bilgileri. `KURA_REGISTRATION_URL` ve `KURA_ADVERTISED_HTTP_URL` bir düğüm kaydedin, böylece **Önbellek** sayfasında görünür ve böylece Kura etkin CLI istemcileri ona yönlendirilebilir (bkz. [İstemciler düğümlerinize nasıl ulaşır](#routing)).

## Depolama ve tahliye {#storage}

Bir düğüm yapıtları `KURA_DATA_DIR` bir CAS depolama bütçesine kadar depolar; bu bütçeyi isteğe bağlı bir değişkenle ayarlayabilirsiniz:

| Değişken | Açıklama |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | Düğümün CAS depolama bütçesi (bayt cinsinden). Pozitif bir tam sayı olmalıdır. Ayarlanmadığında bütçe, şunu tutan dosya sisteminin boyutunun %50'sidir: `KURA_DATA_DIR`. |

Ayarlayıp ayarlamadığınıza bakılmaksızın, bütçe şunu tutan dosya sisteminin %80'i ile sınırlıdır: `KURA_DATA_DIR`, böylece en eski segmenti tahliye etmeden önce yeni bir segment yazan döndürme işlemi diski dolduramaz. Bütçe, minimum 2,5 GiB olacak şekilde 512 MiB'lik tam segmentlere yuvarlanır. Düğüm, başlangıçta çözümlenen bütçeyi günlüğe kaydeder (`resolved CAS segment ring limits`).

Tahliye otomatiktir. Yapıtlar bir segment halkasında depolanır ve bütçeye ulaşıldığında en eski segment tahliye edilir. Eski segmentlerden okunan yapıtlar mevcut segmente terfi ettirilir, böylece sık kullanılan yapıtlar saklanır ve tahliye en uzun süredir kullanılmayanlara en yakın davranır.

Yerleştirin `KURA_DATA_DIR` adanan bir birime. Hem varsayılan bütçe hem de üst sınır, dosya sisteminin boş alanının değil toplam boyutunun yüzdeleridir, bu nedenle aynı dosya sistemindeki diğer veriler bütçenin varsaydığından daha az yer bırakabilir.

## Önbellek isteklerinin kimlik doğrulaması {#cache-auth}

Varsayılan olarak bir düğüm, ağınızda kendisine erişebilen herkese HTTP önbellek API'sini sunar. Çağrı yapanların geçerli bir Tuist belirteci sunmasını zorunlu kılmak ve böylece yalnızca kuruluşunuzun kimliği doğrulanmış üyelerinin okuma ve yazma yapmasını sağlamak için düğümü Tuist sunucunuza yönlendirin. Yukarıdaki bağımsız kurulum tam olarak bunu yapar. Aşağıdaki değişkenlerin hiçbiri tanımlanmamış bir düğüm, kimin istekte bulunduğunu ayırt edemediği için `tuist clean --remote` komutunu reddeder ve daha sonraki bir sürümde hiç başlatılmaz. Ağınız düğüme kimin erişebileceğini zaten kontrol ediyorsa ve düğümün herkese açık olmasını istiyorsanız, `KURA_AUTH_ENABLED=false` olarak ayarlayın ve `KURA_AUTH_TUIST_URL` değişkenini tanımsız bırakın. Bu durumda düğüme erişebilen herkes önbelleği de temizleyebilir.

| Değişken | Değer |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | Tuist sunucu URL'niz |

Yetkilendirme, daha önce ayarladığınız kontrol düzlemi istemcisini yeniden kullanır (`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`) belirteçleri incelemek için kullanır, bu nedenle ek bir kimlik bilgisi gerekmez. Kendi sunucunuzda barındırdığınız bir düğüm  **yalnızca inceleme**: modunda çalışır; simetrik Guardian JWT doğrulayıcı sırrını asla elinde tutmaz (bu sır herhangi bir kiracı için belirteç oluşturabilir ve asla paylaşılmaz), bu nedenle her istek sunucunuza karşı yetkilendirilir. Buna erişemeyen bir düğüm hizmet vermek yerine isteği reddeder ve bunu değiştiren hiçbir ayar yoktur. Tuist tarafından yönetilen düğümler aynı yetkilendirmeyi çalıştırır; tek fark, çoğu isteği yalnızca belirteçten çözmelerine olanak tanıyan doğrulama anahtarını da tutmalarıdır.

## Ağ {#networking}

Bir düğüm, etkinleştirdiğiniz entegrasyonlara bağlı olarak  **giden** bağlantılar kurar:

- belirteç incelemesi için Tuist sunucunuz (`KURA_AUTH_TUIST_URL`), kayıt yoklamaları (`KURA_REGISTRATION_URL`), kullanım (`KURA_CONTROL_PLANE_URL` veya `KURA_AUTH_TUIST_URL`) ve köprülenmiş topolojiye kayıt, ayrıca
- köprülenmiş topolojide, yeniden üretim için yönetilen ağın eş ağ geçididir.

Geliştiricileriniz ve CI sistemleri düğümün  `KURA_ADVERTISED_HTTP_URL` (ve çok düğümlü bir ağ için, düğümler birbirine eş bağlantı noktası üzerinden ulaşır). Bu adreslerin yalnızca  **ağınız içinde**. erişilebilir olması yeterlidir. Herkese açık internete açık olmaları gerekmez.

## Nasıl davranır {#behavior}

- **Köprülenmiş.** Başlangıçta düğüm kaydolur, yönetilen ağın tam önbelleğini çeker ve halkanın hizmet veren bir üyesine dönüşür. İlk çekme işlemi yalnızca bir kez gerçekleşir ve WAN üzerinden önbelleğinizin boyutuna bağlı olarak biraz zaman alabilir. Bundan sonra, düğümdeki yazmalar sürekli olarak yönetilen ağa yayılır. Düğüm katıldıktan sonra yönetilen ağın başka bir yerine yazılan yeni yapıtlar henüz düğüme sürekli olarak yayılmamaktadır (planlanan bir iyileştirme), bu nedenle katılma anındaki çekme işlemini canlı bir yansıma yerine bir anlık görüntü olarak kabul edin.
- **Bağımsız.** Düğüm veya düğümler, altyapınızda yalıtılmış bir ağ olarak çalışır. Varsa, çoğaltma yalnızca kendi düğümleriniz arasında gerçekleşir. Yapılandırıldığında, Tuist'in rolü kontrol düzlemi ile sınırlıdır: pano görünürlüğü, önbellek uç noktası duyurusu, kullanım ölçümü ve belirteç incelemesi. Düğümlerinizi asla hazırlamaz, yükseltmez, onlarla eşleşmez veya içlerine erişmez.

## Doğrulama {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

Köprülenmiş bir düğüm, ağdan çekme yaparken  `state: joining` , ağdan çekme işlemini tamamladığında ise  `state: serving` olarak raporlar. Düğümünüz ayrıca  **Kayıtlı düğümler** bölümü altında, hesabın  **Önbellek** sayfasında, kayıt yoklamaları başladığında görünür hale gelir.

Uzak önbelleğe almayı doğrulamak için  `tuist cache` önbelleğe alınmamış, önbelleğe alınabilir hedeflerle çalıştırın ve Kura günlüklerinde başarılı yüklemeleri doğrulayın. Yalnızca sıfır çıkış durumu, yapıtların depolandığını doğrulamaz.

## Yükseltme {#upgrading}

```bash
docker compose pull
docker compose up -d
```

Düğümler, bir sürüm farkı boyunca yan yana çalışacak şekilde tasarlanmıştır, bu nedenle birden fazla düğüm arasında kademeli bir yükseltme güvenlidir.
