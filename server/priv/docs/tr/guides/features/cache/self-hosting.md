---
{
  "title": "Kendi sunucusunda barındırılan önbellek",
  "titleTemplate": ":title | Önbellek | Kılavuzlar | Tuist",
  "description": "Kendi sunucusunda barındırılan önbellek düğümlerini dağıtın ve bunları Tuist'e bağlayın."
}
---

# Kendi sunucusunda barındırılan önbellek {#self-hosted-cache}

Kendi sunucusunda barındırılan önbellek düğümleri, derleme yapılarını ve önbellek meta verilerini, derleme çıktılarını üreten ve tüketen makinelerin yakınında tutmanıza olanak tanır. CI, geliştirici ofisleri, uzak iş istasyonları veya bölgesel bilgi işlem kümeleri arasında önbellek gecikmesinin önemli olduğu durumlarda bunları kullanın.

Amaç, yalnızca merkezi bir önbelleğin yakında olduğu tek bir ortamda değil, her yerde düşük gecikmeli önbelleğe sahip olmaktır. Her önbellek düğümü okuma ve yazma işlemlerini yerel diskten gerçekleştirirken, ağ (mesh) yapıları ve meta verileri eşler arasında çoğaltarak diğer konumların zamanla aynı önbellekten yararlanmasını sağlar.

> [!NOTE]
> Tuist'in kendi sunucusunda barındırılan önbellek düğümleri,  [Kura](https://github.com/tuist/tuist/tree/main/kura), Tuist'in merkezi olmayan önbellek ağı tarafından desteklenmektedir. Kura, önbellek düğümleri için veri düzlemidir: önbellek okuma ve yazma işlemlerini sunar, yerel durumu diskte saklar ve yapıları ile meta verileri eş düğümlere çoğaltır.

## Kendi sunucusunda barındırılan önbellek Tuist ile nasıl entegre olur {#how-self-hosted-cache-fits-with-tuist}

Tuist'in yönetilen önbelleği  `https://<account>.cache.tuist.dev` kullanır. Kendi sunucusunda barındırılan bir Tuist sunucusuyla, CLI önbellek URL'sini sunucunun  `TUIST_CACHE_ENDPOINTS`  ayarından alır. Bunu ana önbellek sunucunuzun veya yük dengeleyicinizin URL'si olarak ayarlayın. Birden fazla URL içeriyorsa, ilki kullanılır.

Bağlı olduğu özel/özel önbellek düğümleri için **Tuist tarafından barındırılan sunucu**, , geliştirici kabuklarında ve CI'da açık bir uç nokta ayarlayın:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

Bu geçersiz kılma her iki sunucu türünde de önceliklidir ve kendi sunucusunda barındırılan Tuist sunucuları için isteğe bağlıdır. Xcode önbellek arka plan programı için,  `tuist setup cache`  ayarladıktan sonra yeniden çalıştırın, böylece LaunchAgent güncellenmiş ortamı alır.

Kendi sunucunuzda barındırdığınız bir Tuist sunucusu uç noktaları statik yapılandırmadan alır. Tuist tarafından barındırılan sunucuda düğümler bir kimlik bilgisiyle kimlik doğrulaması yapar ve kendilerini kaydeder. Düğümün istekleri nasıl [yetkilendireceğine karar verin](#authorize-requests), ardından aşağıdaki iki bölümden birini kullanarak dağıtın ve ardından bkz. [Düğümleri Tuist'e bağlayın](#connect-nodes-to-tuist).

## İstekleri yetkilendirme {#authorize-requests}

`KURA_AUTH_TUIST_URL`, bir düğüme hangi Tuist sunucusuna karşı belirteçleri doğrulaması gerektiğini söyler. Aşağıdaki dağıtım örnekleri bunu ayarlar, bu nedenle genel bağlantı noktasındaki önbellek istekleri hesabınız için geçerli bir Tuist belirteci gerektirir.

> [!WARNING]
> **`KURA_AUTH_TUIST_URL` içermeyen bir düğüm açıktır.** Bağlantı noktasına erişebilen herkes derleme çıktılarınızı okuyabilir ve üzerine yazabilir; bu da kendi kodlarını geliştiricilerinizin ve CI'ınızın derlemelerine yerleştirmelerine olanak tanır. Kendi barındırdığınız bir sunucuda, <.localized_link href="/guides/server/self-host/server#network-trusted-access">ağ içinde güvenilen erişim</.localized_link> ayrıca ağdaki herkesin oturum açmadan önbelleği okumasına ve üzerine yazmasına olanak tanır, ancak düğüm yine de geçersiz belirteçleri ve diğer hesaplar için yapılan istekleri reddeder. İkisini de yalnızca güvendiğiniz bir ağda kullanın.

Şu üç değere ihtiyacınız var:

- **Tuist sunucusu URL'si:** `https://tuist.dev` veya kendi barındırdığınız sunucunun URL'si.
- **Bir istemci kimliği ve gizli anahtar**, düğümün bu sunucuyla belirteçleri doğrulamak için kullandığı. Tuist tarafından barındırılan sunucuda, [bir düğüm kimlik bilgisi oluşturun](#generate-a-node-credential). Kendi barındırdığınız bir sunucuda, <.localized_link href="/guides/cache/self-host#control-plane-client">çifti kendiniz oluşturun</.localized_link> ve sunucuda da ayarlayın.
- **Hesabınızın [kalıcı kiracı tanımlayıcısı](#match-the-tenant-identifier).** Düğüm diğer tüm hesaplar için yapılan istekleri reddeder, bu nedenle varsayılan değer olan `default`, yetkilendirme açıkken çalışmaz.

> [!WARNING]
> **Bir hesabı yeniden adlandırmak, yetkilendirmenin açık olduğu bir düğümde herkesin erişimini kilitleyebilir.** Düğüm yeni adı öğrenene kadar hem eski hem de yeni ad altındaki istekleri reddeder. `KURA_TENANT_ID` değerini orijinal değerinde tutun. Şu düğümü [kaydettiyseniz](#enroll-the-node-on-boot) yeni adı kendi kendine öğrenir, ancak kayıt işlemi panoda oluşturulan bir kimlik bilgisi ve Tuist tarafından yönetilen bir önbellek bölgesi gerektirir. Bunlara sahip değilseniz, ki bu çoğu kendi barındırdığınız sunucuları da içerir, hesabı yeniden adlandırmadan veya zaten yeniden adlandırılmış bir hesap için yetkilendirmeyi açmadan önce bizimle [contact@tuist.dev](mailto:contact@tuist.dev) adresinden iletişime geçin.

> [!IMPORTANT]
> `KURA_AUTH_TUIST_URL` yalnızca genel bağlantı noktasını korur. Eş bağlantı noktası, bu örneklerde 7443, belirteçleri asla doğrulamaz ve ona erişebilen herkes önbelleği okuyabilir, yazabilir ve silebilir. Yalnızca diğer düğümlerinizin ona erişmesine izin verin veya [mTLS ile güvenceye alın](#build-a-cache-mesh).

Zaten `default` kiracısıyla çalışan bir düğüm için yetkilendirmeyi açmak istiyorsanız, kiracısını da değiştirmeniz gerekir. Yapıtlar kiracı başına saklanır, bu nedenle düğüm artık sahip olduğu yapıtları kullanmaz. Bir ağda, her düğümü değiştirin: düğümler yapıtları birbirinden kopyalar, bu nedenle birinin açık bir düğüme yazdığı yapıtlar diğerlerine ulaşabilir.

Güvenmediğiniz kişiler önbellek açıkken ona erişebildiyse, tüm düğümleri durdurun, tüm veri birimlerini boşaltın ve ancak bundan sonra yeniden başlatın. Başka bir düğüm hala çalışırken boşalttığınız düğüm, eski yapıtları geri kopyalar. Düğümleri kaydettiyseniz, Tuist tarafından yönetilen düğümler de bu yapıtları tutabilir, bu nedenle öncelikle bizimle [contact@tuist.dev](mailto:contact@tuist.dev) adresinden iletişime geçin.

Ağınız düğüme kimlerin erişebileceğini zaten kontrol ediyorsa veya yerel bir deneme çalıştırıyorsanız, düğümü açık tutabilirsiniz: `KURA_AUTH_ENABLED=false` ayarlayın ve `KURA_AUTH_TUIST_URL` ayarını boş bırakın. Düğüme erişebilen herkes daha sonra önbelleği okuyabilir, üzerine yazabilir ve temizleyebilir.

Helm chart ile, `auth.enabled` değerini varsayılanında bırakın ve değişkeni values dosyanızda ayarlayın. Yalnızca `auth.enabled: false` bunu ayarlamaz:

```yaml
extraEnv:
  - name: KURA_AUTH_ENABLED
    value: "false"
```

> [!IMPORTANT]
> **Her düğümde iki değişkenden birini ayarlayın.** İkisine de sahip olmayan bir düğüm yine de önbelleğe hizmet eder, ancak her başlatmada bir uyarı günlüğe kaydeder ve kimin istekte bulunduğunu ayırt edemediği için `tuist clean --remote` komutunu reddeder. Daha sonraki bir sürüm, bunlardan biri olmadan başlatılamayacaktır.

## Kubernetes üzerinde dağıtın {#deploy-on-kubernetes}

Kura, GitHub Container Registry aracılığıyla bir Helm chart olarak dağıtılır. Kura'yı  `StatefulSet` kalıcı birimler, eş keşfi için başsız bir hizmet ve HTTP ile gRPC trafiği için normal bir hizmet ile birlikte dağıtır.

Düğümün kimlik bilgisini bir Secret içinde saklayın, ardından chart'ı yetkilendirme açık olarak kurun:

```bash
kubectl create namespace kura
kubectl --namespace kura create secret generic kura-credentials \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  --from-literal=KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace kura \
  --version <version> \
  --set image.tag=<tag> \
  --set config.region=local \
  --set config.tenantId=<permanent-kura-tenant> \
  --set auth.enabled=true \
  --set auth.tuistUrl=https://tuist.dev \
  --set 'extraEnvFrom[0].secretRef.name=kura-credentials'
```

`auth.enabled` ve `auth.tuistUrl` değerlerini birlikte ayarlayın. Yalnızca URL ile chart yetkilendirmeyi kapalı bırakır. Yalnızca `auth.enabled` ile düğüm başlatılmaz.

Aynı kümedeki kendi sunucusunda barındırılan bir Tuist sunucusu için ana önbellek uç noktasını yapılandırın:

```yaml
server:
  cacheEndpointUrl: "http://kura.kura.svc.cluster.local:4000"
```

Bu,  `TUIST_CACHE_ENDPOINTS`  sunucu podunda ayarlar. Geliştirici makinelerinin ve CI'ın erişebileceği bir adres kullanın; yukarıdaki küme yerel hizmet adı, küme içinde çalışan istemciler için uygundur.

> [!IMPORTANT]
> Her Kura düğümü kendine ait  `KURA_DATA_DIR` sahip olmalıdır. Kura, veri dizini üzerinde uygulama düzeyinde bir yazma kilidi alır ve tam olarak bir sürecin ona sahip olmasını bekler. Kubernetes'te, pod başına bir kalıcı birim kullanın. Kubernetes dışında, birden fazla süreci aynı bağlanan dizine yönlendirmeyin.

## Kubernetes olmadan dağıtın {#deploy-without-kubernetes}

Kura ayrıca VM'lerde veya çıplak metal (bare-metal) ana makinelerde normal bir konteyner olarak çalışabilir. Bu modda, süreç denetimi, kalıcı depolama, yönlendirme ve eş keşfinden siz sorumlusunuz.

En azından her düğümün kalıcı bir veri dizinine, geçici bir dizine, genel bir önbellek bağlantı noktasına (bir dinleyici hem HTTP önbellek API'sine hem de REAPI gRPC'ye hizmet eder), dahili bir eş URL'sine ve statik bir eş listesine veya bir keşif mekanizmasına ihtiyacı vardır:

```bash
docker run -d --name kura \
  -p 4000:4000 \
  -p 7443:7443 \
  -v /var/lib/kura:/var/cache/kura \
  -e KURA_PORT=4000 \
  -e KURA_INTERNAL_PORT=7443 \
  -e KURA_TENANT_ID=<permanent-kura-tenant> \
  -e KURA_REGION=local \
  -e KURA_TMP_DIR=/var/cache/kura/tmp \
  -e KURA_DATA_DIR=/var/cache/kura \
  -e KURA_NODE_URL=http://kura-1.internal:7443 \
  -e KURA_PEERS=http://kura-1.internal:7443,http://kura-2.internal:7443 \
  -e KURA_OTEL_SERVICE_NAME=kura-1 \
  -e KURA_OTEL_DEPLOYMENT_ENVIRONMENT=production \
  -e KURA_AUTH_TUIST_URL=https://tuist.dev \
  -e KURA_CONTROL_PLANE_CLIENT_ID=<client ID> \
  -e KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret> \
  ghcr.io/tuist/kura:<tag>
```

Kendi sunucusunda barındırılan bir Tuist sunucusunda, geliştirici makinelerinin ve CI'ın erişebileceği ana önbellek URL'sini yapılandırın:

```bash
TUIST_CACHE_ENDPOINTS=https://cache.example.com
```

## Düğümleri bir yük dengeleyicinin arkasına yerleştirin {#load-balancers}

İstemciler her önbellek uç noktası URL'sini hem HTTP hem de gRPC için kullanır: HTTP'yi sağlık kontrolleri ve HTTP önbellek API'si için, gRPC'yi ise modül önbelleği ve Bazel'in uzak önbelleği için kullanır. İstemciler ile Kura arasındaki herhangi bir giriş (ingress), yük dengeleyici veya CDN, her ikisini de aynı ana bilgisayar adı ve bağlantı noktasında iletmelidir. Bu, istemcilerin aldığı her uç nokta için geçerlidir, çünkü CLI en hızlı yanıt vereni seçer. gRPC Kura'ya ulaşamazsa, CLI uzak modül önbelleğe almanın kullanılamadığı konusunda uyarır ve yalnızca yerel modül önbelleğini kullanır.

Bu yol öneklerini Kura'ya HTTP/2 üzerinden gRPC olarak, diğer her şeyi ise HTTP olarak yönlendirin:

| Yol öneki | Kullanan |
| --- | --- |
| `/build.bazel.remote.execution.v2.` | Modül önbelleği, Bazel |
| `/google.bytestream.` | Modül önbelleği, Bazel |
| `/build.bazel.remote.asset.v1.` | Bazel |
| `/google.devtools.build.v1.` | Bazel derleme olayları |

Kura, düz metin HTTP/2 (h2c) trafiğini `KURA_PORT`, ve TLS üzerinden HTTP/2 trafiğini `KURA_HTTPS_PORT` şu ayarlandığında `KURA_PUBLIC_TLS_CERT_PATH` ve `KURA_PUBLIC_TLS_KEY_PATH` olarak ayarlandığında. Proxy'niz, ingress-nginx'de olduğu gibi, istekler arasında yukarı akış bağlantılarını yeniden kullanıyorsa şunu ayarlayın: `KURA_GATEWAY_GRPC_PORT` ve gRPC trafiğini bunun yerine o bağlantı noktasına gönderin. Yalnızca gRPC'ye hizmet eder, bu nedenle HTTP/1.1 ve gRPC istekleri hiçbir zaman bir bağlantıyı paylaşmaz.

gRPC yönlendirmelerini şu şekilde yapılandırın:

- İstek gövdesi boyut sınırı yok. Bir yükleme, tek bir istekte 2 GiB'a kadar tek bir dosya gönderir.
- İstek ve yanıt arabelleğe alma kapalıdır.
- En az 300 saniyelik okuma, gönderme ve boşta kalma zaman aşımları.

Kura, gRPC sağlık denetimi hizmetini sunmaz. Düğümleri HTTP üzerinden şu adreste sağlık denetiminden geçirir: `/ready`. Yük dengeleyiciniz bir gRPC sağlık denetimi gerektiriyorsa, şunu çağırın: `/build.bazel.remote.execution.v2.Capabilities/GetCapabilities` ve şu gRPC durum kodlarını kabul edin: `0` ve `16`. Yetkilendirmesi etkin bir düğüm, belirteç olmadan bir isteği şu şekilde yanıtlar: `16` (`UNAUTHENTICATED`).

### ingress-nginx {#load-balancers-ingress-nginx}

Helm chart ile, HTTP ingress'i şu adreste tutun: `/` ve aynı ana bilgisayar için bir gRPC ingress ekleyin. Yalnızca HTTP ingress TLS bildirir:

```yaml
service:
  gatewayGrpcPort: 4001

ingress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.example.com
      secretName: kura-tls

grpcIngress:
  enabled: true
  className: nginx
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "GRPC"
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/proxy-body-size: "0"
    nginx.ingress.kubernetes.io/proxy-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
    nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
  hosts:
    - host: kura.example.com
      paths:
        - path: /build\.bazel\.remote\.execution\.v2\.
          pathType: ImplementationSpecific
        - path: /google\.bytestream\.
          pathType: ImplementationSpecific
        - path: /build\.bazel\.remote\.asset\.v1\.
          pathType: ImplementationSpecific
        - path: /google\.devtools\.build\.v1\.
          pathType: ImplementationSpecific
```

### AWS Application Load Balancer {#load-balancers-aws-alb}

gRPC hedef gruplarının bir HTTPS dinleyicisine ihtiyacı vardır. Bu dinleyicide:

1. Varsayılan kuralı, protokol sürümü `HTTP1` üzerinde `KURA_PORT`, HTTP üzerinden şu adreste sağlık denetimi yapılır: `/ready`.
2. Protokol sürümü `gRPC`, şu protokolü kullanarak `HTTP` üzerinde `KURA_GATEWAY_GRPC_PORT` (veya `KURA_PORT`) veya şu protokolü `HTTPS` üzerinde `KURA_HTTPS_PORT`. Sağlık denetimini yukarıda açıklandığı gibi yapılandırın.
3. Şu yol kalıplarını ileten bir kural ekleyin: `/build.bazel.remote.execution.v2.*`, `/google.bytestream.*`, `/build.bazel.remote.asset.v1.*`, ve `/google.devtools.build.v1.*` ikinci hedef grubuna yönlendirin.
4. Yük dengeleyicinin boşta kalma zaman aşımını en az 300 saniyeye yükseltin.

### CDN'ler {#load-balancers-cdns}

Bir düğümün önündeki CDN, gRPC'yi desteklemeli ve güvenlik duvarı kurallarında gRPC yollarını engellememelidir. İstemciler büyük yapıları en fazla 2 MiB'lık parçalar halinde yükler ve düğümün bunları birleştirmesini sağlar, böylece hiçbir istek büyük bir gövdeye veya uzun bir yüklemeye ihtiyaç duymaz. Modül önbelleği ve Xcode derleme önbelleği bunu yapar; Bazel de şununla derlendiğinde bunu yapar: `--experimental_remote_cache_chunking` (Bazel 8.7 ve 9.1 veya üzeri). Bu bayrak olmadan, Bazel her çıktıyı tek bir istekte yükler, bu nedenle CDN'in ayrıca büyük istek gövdelerine ve en yavaş bağlantınızda en büyük çıktılarınızın ihtiyaç duyduğu kadar süren yüklemelere izin vermesi gerekir. CDN'iniz bu gereksinimleri karşılayamıyorsa, istemcilere onu atlayan bir ana bilgisayar adı verin, örneğin yalnızca DNS kaydı.

#### Cloudflare {#load-balancers-cloudflare}

Modül önbelleğe alma, herhangi bir planda proxy'lenmiş bir Cloudflare ana bilgisayar adı üzerinden çalışır. Bölgede:

1. Altında **Ağ**, açın **gRPC**.
2. Altında **SSL/TLS**, şifreleme modunu şu şekilde ayarlayın: **Full** veya **Full (strict)**. Cloudflare, kaynağa 443 numaralı bağlantı noktasından bağlanır, bu nedenle kaynak burada TLS sunmalı ve ALPN üzerinden HTTP/2 sunmalıdır.
3. Yukarıda listelenen gRPC yollarını hiçbir WAF özel kuralının veya yönetilen kuralın engellemediğinden emin olun.

Cloudflare, kaynak yaklaşık iki dakika boyunca yanıt vermeye başlamazsa isteği sonlandırır. Olmadan bir Bazel yükleme `--experimental_remote_cache_chunking` yalnızca son baytı ulaştığında yanıtlanır, bu nedenle Cloudflare üzerinde bu tür yüklemeler bundan daha uzun sürdüğünde başarısız olur.

## Düğümleri Tuist'e bağlayın {#connect-nodes-to-tuist}

İstemci yönlendirmesini yapılandırın ve düğümlerinizi Tuist'e kaydedin; böylece adresleri, hazırlık durumları ve kullanımları kontrol panelinde görünür.

Bir **kendi barındırdığınız Tuist sunucusunda**, uç noktaları statik olarak şununla bildirirsiniz `TUIST_CACHE_ENDPOINTS`, `TUIST_CACHE_ENDPOINT` yukarıdaki dağıtım bölümlerinde gösterildiği gibi. CLI, yapılandırılan ilk URL'yi kullanır.

bu URL'yi tek bir istemci için geçersiz kılar. **Şurada:**, Tuist tarafından barındırılan sunucuda `TUIST_CACHE_ENDPOINT` ayarlayın

> [!IMPORTANT]
> **!ÖNEMLİ**
>
> Enterprise plan **ve şunu bulun:** Kendi barındırılan sunucular

### bölümü yalnızca bu plandaki hesaplar için görünür. {#generate-a-node-credential}

Düğüm kimlik bilgisi oluşturun **Önbellek**, Önbellek **ve şunu bulun:**. Kendi barındırılan sunucular **Şunu seçin:** Kimlik bilgisi oluştur

bir istemci kimliği ve gizli anahtar oluşturmak için.

Kimlik bilgisi yalnızca onu oluşturan hesap için trafiği yetkilendirir.

### Düğümü açılışta kaydet {#enroll-the-node-on-boot}

Kayıt, bir düğümü çalıştırmanın önerilen yoludur. Ayarlayın `KURA_ENROLL_ON_BOOT` ve düğüme kimlik bilgilerini ve kendi eş URL'sini verin:

```bash
KURA_ENROLL_ON_BOOT=true
KURA_AUTH_TUIST_URL=https://tuist.dev
KURA_CONTROL_PLANE_URL=https://tuist.dev
KURA_CONTROL_PLANE_CLIENT_ID=<client ID>
KURA_CONTROL_PLANE_CLIENT_SECRET=<client secret>
KURA_NODE_URL=https://kura-1.internal:7443
```

Bunları düğümün diğer gerekli ayarlarına ekleyin: bağlantı noktaları, bölge, veri ve geçici dizinler ve `KURA_OTEL_*` değişkenleri. `KURA_PEERS` ayarını boş bırakın, çünkü `http://` eş URL'leri kayıtlı bir düğümün başlatılmasını engeller. `KURA_TENANT_ID` ayarını da boş bırakın veya kalıcı kiracıya ayarlayın: kayıt, ayarladığınız bir değerin yerine geçmez.

Bir düğümü kaydetmek için onu bir kapsayıcı olarak çalıştırın. Helm chart'ında kayıt için ayar yoktur ve varsayılan `http://` eş URL'leri kayıtlı bir düğümün başlatılmasını engeller.

Düğüm anahtar çiftini yerel olarak oluşturur, böylece özel anahtar hiçbir zaman düğümü terk etmez ve imzalı bir eş sertifikası, hesap CA'sı, kiracı tanımlayıcısı ve eş listesi alır. Bu, aksi takdirde elle yapılandıracağınız her şeydir: kayıtlı bir düğümün `KURA_TENANT_ID`, `KURA_PEERS` veya eş TLS kurulumuna ihtiyacı yoktur. `KURA_AUTH_TUIST_URL` değerine ihtiyacı vardır: kayıt işlemi açmaz [yetkilendirme](#authorize-requests).

Bırakın `KURA_INTERNAL_TLS_*` ayarlanmamış: kayıt, sertifika materyalini bir `tls` altındaki bir dizine `KURA_DATA_DIR`. Bu yolları yalnızca kayıt yapmak yerine sertifikaları kendiniz sağladığınızda ayarlayın, şu şekilde açıklandığı gibi: [Bir önbellek ağı oluşturun](#build-a-cache-mesh).

Bir hesabın ağına ilk kez katılan bir düğüm, halkanın hizmet veren bir üyesi haline gelmeden önce hesabın mevcut önbelleğini çeker. Veri birimini tüm önbellek için boyutlandırın ve ilk katılmanın geniş alan bağlantısında biraz zaman almasını bekleyin. Düğüm, `joining` senkronize olana kadar, ardından `serving`.

### Uç noktayı duyurun {#advertise-the-endpoint}

Kayıt, ağa katılmanızı sağlar. Kayıt işlemi, düğümün istemciye dönük adresini ve Tuist'e hazır olduğunu bildirir. Kayıt değişkenlerini ayarlayın:

```bash
KURA_REGISTRATION_URL=https://tuist.dev/_internal/kura/mesh/registrations
KURA_ADVERTISED_HTTP_URL=https://kura-1.example.com:4443
```

Düğüm, 180 saniyelik bir kiralama süresine karşı her 60 saniyede bir heartbeat sinyali gönderir. Tuist, kiralama süresi dolduğunda kaydını kullanılamaz olarak değerlendirir. Tuist düğümü asla çağırmaz, bu nedenle düğümün internetten değil, yalnızca istemcileriniz tarafından erişilebilir olması yeterlidir.

### Düğümün hizmet verdiğini doğrulayın {#verify-the-node-is-serving}

Tekrar **Önbellek** panosunda, düğüm **Kayıtlı düğümler** uç noktası, bölgesi, durumu ve son heartbeat sinyali ile birlikte görünür. Hiç görünmeyen bir düğüm, kayıt uç noktasına ulaşamıyor veya yetkilendirmede başarısız oluyor. Görünüp sonra kaybolan bir düğüm, heartbeat sinyali göndermeyi veya kendini hazır olarak bildirmeyi durdurmuştur.

### Hesabın kalıcı kiracı tanımlayıcısını kullanın {#match-the-tenant-identifier}

`KURA_TENANT_ID`, hesabın kalıcı önbellek kimliğidir. Hiç yeniden adlandırılmamış bir hesap için, küçük harfle yazılmış hesap tanıtıcısına eşittir. Yeniden adlandırmadan sonra, yedek düğümler dahil tüm düğümlerde orijinal değeri koruyun; bu değeri değiştirmek farklı bir depolama ad alanı seçilmesine neden olur ve hesabı yeniden adlandırmak depolanan artefaktları taşımaz. İstekleri zaten yetkilendiren bir düğümden tenant değerini yeniden kullanın veya hesabın geçerli URL'sinden tahmin etmek yerine kayıt işlemi sırasında döndürülen `tenant_id` değerini kullanın. Kendi sunucunuzda barındırdığınız bir sunucuda, hesabın `kura_tenant_id` veritabanı alanını da okuyabilirsiniz. Yetkilendirme gerektirmeyen bir düğümden `default` değerini kopyalamayın.

Kontrol düzlemi, heartbeat'teki kiracıyı kimlik bilgisiyle çözümlenen hesapla karşılaştırır ve bir uyuşmazlığı `409 tenant_mismatch` ile reddeder; bu nedenle yanlış değere sahip bir düğüm başarıyla kimlik doğrulaması yapar ancak yine de asla kaydolmaz.

> [!IMPORTANT]
> Helm chart bunu varsayılan olarak `default` değerine ayarlar. Düğümü kaydetmeden önce bunu hesabın tenant tanımlayıcısı ile değiştirin. Kayıt işlemi bu değeri sağladığı için, kayıt olan bir konteyner bunu ayarlanmamış bırakabilir.

Kayıt işlemi yapmayan bir düğüm `KURA_TENANT_ID` değerine ihtiyaç duyar ve bu değer olmadan başlatılamaz. Değişken tanımlanmış ancak boşsa kayıt devre dışı bırakılır: panoda hiçbir şey görünmez ve herhangi bir hata bildirilmez. Bir düğüm sağlıklıysa ancak **Kayıtlı düğümler**, içinde eksikse önce bu değişkeni kontrol edin.

### İstemcilerinizin erişebileceği bir duyurulan URL seçin {#choose-an-advertised-url}

Şunun için istemci tarafından erişilebilir bir adres kullanın: `KURA_ADVERTISED_HTTP_URL` ve Tuist sunucusunda veya CLI'de yapılandırılan önbellek URL'si için.

Yalnızca dahili bir ana bilgisayar adı, onu kullanmak üzere yapılandırılmış her istemci bu adı çözümleyip erişebildiğinde uygundur. Farklı ağlardaki istemciler için paylaşılan, erişilebilir bir adres kullanın veya her ortam için erişilebilir bir önbellek düğümü yapılandırın.

## Bir önbellek ağı oluşturun {#build-a-cache-mesh}

Bir önbellek ağı, önbellek kapasitesini ihtiyaç duyan hesaplamanın yanına yerleştirmenize olanak tanır. Bir şirket, ana CI runner'larının yakınında bir düğüm, Avrupa'daki geliştiricilere yakın başka bir düğüm ve bir ABD ofisinin veya bölgesel derleme kümesinin yakınında başka bir düğüm çalıştırabilir. Her konum en yakın düğüme karşı okuma ve yazma yaparken, Kura arka planda yapıları ve meta verileri çoğaltır, böylece diğer konumlardaki sonraki derlemeler aynı çıktıları yeniden kullanabilir.

Mesh yalnızca düğümler Kura'nın dahili eş bağlantı noktası üzerinden birbirine ulaşabiliyorsa çalışır. Bu eş düzlemi, Tuist istemcilerinin kullandığı genel önbellek uç noktalarından ayrıdır. Kura bunu üyelik kontrolü, yeni katılan düğümleri geri doldurma ve yerel yazmalar kabul edildikten sonra yapıları çoğaltmak için kullanır.

Eş düzlemini [mTLS](https://en.wikipedia.org/wiki/Mutual_authentication) düğümler bölgeler, bulutlar, VPC'ler, ofisler veya önbellek dağıtımına tamamen özel olmayan herhangi bir ağ üzerinden iletişim kurduğunda kullanmanızı şiddetle tavsiye ederiz. mTLS etkinleştirildiğinde, Kura dahili çoğaltma uç noktalarını yalnızca yapılandırılmış CA tarafından imzalanan bir sertifika sunan eşlere hizmet eder. Eş sertifikaları, düğümlerin birbirini çağırmak için kullandığı DNS adlarını kapsamalı ve eş URL'leri `https://` dahili bağlantı noktasında

> [!NOTE]
> Tuist tarafından barındırılan bir kontrol düzlemine kaydolacak düğümler, kayıt işlemi sırasında eş sertifikalarını ve hesap CA'sını alır; bu nedenle aşağıdaki manuel adımlar kayıt işlemi yapmayan mesh'ler için geçerlidir.

Örneğin, bu komut özel bir CA ve küçük bir mesh'teki her düğüm tarafından bağlanabilen bir eş sertifikası oluşturur. DNS adlarını, düğümlerinizin `KURA_NODE_URL` ve `KURA_PEERS`.

```bash
mkdir -p kura-peer-tls
cd kura-peer-tls

openssl ecparam -genkey -name prime256v1 -noout -out ca.key
openssl req -x509 -new -key ca.key -sha256 -days 3650 \
  -subj "/CN=kura-peer-ca" \
  -out ca.pem

openssl ecparam -genkey -name prime256v1 -noout -out tls.key
openssl req -new -key tls.key \
  -subj "/CN=kura-peer" \
  -out peer.csr

cat > peer.ext <<'EOF'
subjectAltName = DNS:kura-0.kura-headless.kura.svc.cluster.local,DNS:kura-1.kura-headless.kura.svc.cluster.local,DNS:kura-2.kura-headless.kura.svc.cluster.local,DNS:kura-1.internal,DNS:kura-2.internal
extendedKeyUsage = serverAuth,clientAuth
keyUsage = digitalSignature,keyEncipherment
EOF

openssl x509 -req -in peer.csr \
  -CA ca.pem \
  -CAkey ca.key \
  -CAcreateserial \
  -out tls.crt \
  -days 730 \
  -sha256 \
  -extfile peer.ext
```

### Düğümler arası senkronizasyon {#catch-up-between-nodes}

Bir mesh'e katılan veya yeniden katılan bir düğüm **geri doldurur**: her eşin girdilerini en yeniden eskiye doğru tarar ve eksik olanları çeker; canlı çoğaltma ise eş görünür durumdayken yapılan yazmaları kapsar. Bir geri doldurma geçişi, eşin en yeni girdisinden düğümün segment halkası ufkuna ve son tamamlanan geçişe kadar geriye dönük olarak ilerler; böylece bir düğümün yakın verileri tutması garanti edilir, ancak hepsini tutması zorunlu değildir. `KURA_BACKFILL_MARGIN_PERCENT` ufkun ne kadar geriye dönük olduğunu ayarlar.

Bir mesh çalıştırmadan önce bilinmesi gereken iki önemli sonuç vardır:

- Bir düğüm `/ready` segment halkası `KURA_BACKFILL_READY_RING_PERCENT` dolu **veya** ilk geri doldurma döngüsü tamamlandığında hazır durumuna geçer ve hazırlık durumu işlem ömrünün geri kalanında korunur. Sonraki bir eş dalgalanması, hizmet veren bir düğümü hiçbir zaman rotasyondan çıkarmaz.
- Bir döngü ayrıca bir eş yeterince uzun süre erişilemez olduğunda da tamamlanır. Bu nedenle, tek eşi kapalı olan bir düğüm, çok az veya hiç veri tutmadan Hazır durumuna geçer. Hatalar yerine önbellek ıskalamalarına hizmet eder. `/status/rollout` bildirir `backfill_initial_cycle` (`pending`, `complete` veya `degraded`) bir dağıtımı bu farka göre kısıtlamak istiyorsanız.

**Geri doldurma değişikliği üzerinden bir mesh'i yükseltme** Geri doldurma öncesi Kura sürümleri, artık kaldırılmış olan farklı bir eş protokolü üzerinden yakalama yapar. Her düğümü geri doldurma çalıştıran bir sürüme **önce** yalnızca geri doldurma protokolünü destekleyen bir sürüme geçmeden önce güncelleyin. İki protokoldeki düğümler birbirinden yakalama yapamaz: sıcak bir düğüm biriminden hizmet vermeye devam eder ancak farkını kapatmayı durdurur ve o pencerede boş bir birimde başlayan bir düğüm asla Hazır olmaz. Grafik `KURA_BACKFILL_ENABLED=true` sizin için ayarlar, bu nedenle önce grafik yükseltmesi bunu kapsar. Tek bir `helm upgrade` grafiği ve imajı birlikte taşıyan bunu kapsamaz.

mTLS'ye ek olarak ağ düzeyinde kısıtlamalar kullanın. Kubernetes'te, Kura'yı bir `StatefulSet` olarak çalıştırın; her pod için bir kalıcı birim ve eş keşfi için başsız bir hizmet kullanın, ardından dahili eş bağlantı noktasına yalnızca aynı önbellek dağıtımına ait pod'lar arasında izin verin; örneğin bir `NetworkPolicy`ile. Kubernetes dışında, her düğüme kararlı bir DNS adı veya IP adresi verin, mesh'i diğer düğümlerin dahili URL'leriyle başlatın ve yalnızca önbellek düğümlerinin eş bağlantı noktasına ulaşabilmesi için güvenlik duvarı kuralları veya güvenlik grupları kullanın. Genel önbellek trafiği dahili eş düzlemi üzerinden değil, genel HTTP veya gRPC uç noktaları üzerinden girmelidir.

## Yapılandırma {#configuration}

Helm grafiği, ortak çalışma zamanı ayarlarını `values.yaml`dosyasından oluşturur. Kura'yı Kubernetes olmadan çalıştırırsanız, aynı değişkenleri doğrudan işlem üzerinde ayarlayın. Grafiğin doğrudan eşleştirmedikleri değişkenler `extraEnv` veya `extraEnvFrom`.

| Ortam değişkeni | Açıklama | Zorunlu | Varsayılan | Helm değeri |
| --- | --- | --- | --- | --- |
| `KURA_PORT` | Herkese açık önbellek bağlantı noktası. Tek bir dinleyici HTTP önbellek API'sine, sağlık uç noktalarına ve Bazel/Buck2 REAPI gRPC'ye (h2c) hizmet eder. | Evet | Varsayılan yok | `service.httpPort` |
| `KURA_INTERNAL_PORT` | Kura eşleri tarafından kullanılan dahili HTTP veya mTLS bağlantı noktası. | Evet | Varsayılan yok | `peerTls.internalPort` |
| `KURA_TENANT_ID` | Düğüm için varsayılan kiracı tanımlayıcısı. | Evet | Varsayılan yok | `config.tenantId` |
| `KURA_REGION` | Metriklerde ve çoğaltma durumunda kullanılan bölge etiketi. | Evet | Varsayılan yok | `config.region` |
| `KURA_TMP_DIR` | Hazırlanmış istek gövdeleri ve çok parçalı birleştirme için geçici dizin. | Evet | Varsayılan yok | Şuna sabit: `/var/cache/kura/tmp` |
| `KURA_TMP_DIR_MAX_BYTES` | Şuraya kabul edilen maksimum hazırlanmış bayt: `KURA_TMP_DIR` istemler geri basınca maruz kalmadan önce. | Hayır | `8589934592` | `config.tmpDirMaxBytes` |
| `KURA_DATA_DIR` | Üst veri durumu ve segment dosyaları için kalıcı dizin. | Evet | Varsayılan yok | Şuna sabit: `/var/cache/kura` |
| `KURA_NODE_URL` | Diğer eşlerin bu düğüme ulaşmak için kullandığı kanonik dahili URL. | Evet | Varsayılan yok | Pod DNS adından ve `peerTls.internalPort` |
| `KURA_PEERS` | Keşif yakınsamadan önce kullanılan tohum eş listesi. | Hayır | `KURA_NODE_URL` | StatefulSet replikalarından türetilmiştir |
| `KURA_DISCOVERY_DNS_NAME` | Otomatik eş keşfi için kullanılan DNS adı. | Hayır | Devre dışı | Şununla etkinleştirildi `config.discovery.enabled` |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` | Eş mTLS'sini doğrulamak için kullanılan CA sertifikası. | Hayır | Devre dışı veya şu koşulda türetilmiş `KURA_DATA_DIR` düğüm kaydolduğunda | `peerTls.enabled` ve `peerTls.caCertFileName` |
| `KURA_INTERNAL_TLS_CERT_PATH` | Dahili eş mTLS dinleyicisi tarafından kullanılan sertifika. | Hayır | Devre dışı veya şu koşulda türetilmiş `KURA_DATA_DIR` düğüm kaydolduğunda | `peerTls.enabled` ve `peerTls.certFileName` |
| `KURA_INTERNAL_TLS_KEY_PATH` | Dahili eş mTLS dinleyicisi tarafından kullanılan özel anahtar. | Hayır | Devre dışı veya şu koşulda türetilmiş `KURA_DATA_DIR` düğüm kaydolduğunda | `peerTls.enabled` ve `peerTls.keyFileName` |
| `KURA_PUBLIC_TLS_CERT_PATH` | Ortak barındırılan HTTPS dinleyicisinde TLS'yi sonlandırmak için kullanılan sertifika (`KURA_HTTPS_PORT`). | Hayır | Devre dışı | `extraEnv` |
| `KURA_PUBLIC_TLS_KEY_PATH` | Şununla eşleşen özel anahtar `KURA_PUBLIC_TLS_CERT_PATH`. | Hayır | Devre dışı | `extraEnv` |
| `KURA_HTTPS_PORT` | Aynı ortak barındırılan HTTP + gRPC yüzeyine hizmet veren TLS bağlantı noktası (ALPN ile uzlaşılan). Yalnızca genel TLS yolları ayarlandığında bağlanır. | Hayır | `4443` | `extraEnv` |
| `KURA_GATEWAY_GRPC_PORT` | Yalnızca gRPC API'lerine hizmet veren, yukarı akış bağlantılarını yeniden kullanan proxy'ler için düz metin HTTP/2 bağlantı noktası. Bakınız [Düğümleri bir yük dengeleyicinin arkasına yerleştirin](#load-balancers). | Hayır | Devre dışı | `service.gatewayGrpcPort` |
| `KURA_FILE_DESCRIPTOR_POOL_SIZE` | İstek ve arka plan G/Ç için dosya tanımlayıcı bütçesi. | Hayır | Otomatik türetilmiş | `config.fileDescriptors.poolSize` |
| `KURA_FILE_DESCRIPTOR_ACQUIRE_TIMEOUT_MS` | FD arka basıncının tahsisi başarısız kılmadan önce bir isteğin ne kadar beklediği. | Hayır | `5000` | `config.fileDescriptors.acquireTimeoutMs` |
| `KURA_SEGMENT_HANDLE_CACHE_SIZE` | Sabitlenmiş segment okuma tanıtıcılarının maksimum sayısı. | Hayır | Otomatik türetilmiş | `config.fileDescriptors.segmentHandleCacheSize` |
| `KURA_DRAIN_COMPLETION_TIMEOUT_MS` | Kapatma sırasında devam eden HTTP ve gRPC çalışmaları için tolerans süresi. | Hayır | `240000` | `config.shutdown.drainCompletionTimeoutMs` |
| `KURA_MEMORY_SOFT_LIMIT_BYTES` | Kura'nın isteğe bağlı bellek kullanımını azaltmaya başladığı yumuşak bellek eşiği. | Hayır | Otomatik türetilmiş | `config.memory.softLimitBytes` |
| `KURA_MEMORY_HARD_LIMIT_BYTES` | Kura'nın çoğaltmayı duraklattığı ve sıcak önbellekleri budadığı sert bellek eşiği. | Hayır | Otomatik türetilmiş | `config.memory.hardLimitBytes` |
| `KURA_MANIFEST_CACHE_MAX_BYTES` | Bellek içi manifest önbelleğinin maksimum boyutu. | Hayır | Otomatik türetilmiş | `config.memory.manifestCacheMaxBytes` |
| `KURA_MAX_KEYVALUE_BYTES` | İstek başına maksimum anahtar-değer yük boyutu. | Hayır | `1048576` | `config.memory.maxKeyvalueBytes` |
| `KURA_METADATA_STORE_MAX_OPEN_FILES` | Meta veri deposu için ayrılmış dosya tanımlayıcı bütçesi. | Hayır | Otomatik türetilmiş | `config.metadataStore.maxOpenFiles` |
| `KURA_METADATA_STORE_MAX_BACKGROUND_JOBS` | Meta veri deposu için arka plan boşaltma ve sıkıştırma eşzamanlılığı. | Hayır | Otomatik türetilmiş | `config.metadataStore.maxBackgroundJobs` |
| `KURA_METADATA_STORE_READ_CACHE_BYTES` | Meta veri deposu okuma önbelleğinin kapasitesi. | Hayır | Otomatik türetilmiş | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES` | Meta veri yazma arabelleğe alma için ayrılmış toplam bellek bütçesi. | Hayır | Otomatik türetilmiş | `extraEnv` |
| `KURA_METADATA_STORE_WRITE_BUFFER_BYTES` | Boşaltma öncesi her meta veri yazma arabelleğinin boyutu. | Hayır | Otomatik türetilmiş | `extraEnv` |
| `KURA_METADATA_STORE_MAX_WRITE_BUFFERS` | Bellekte tutulan maksimum meta veri yazma arabelleği sayısı. | Hayır | Otomatik türetilmiş | `extraEnv` |
| `KURA_MULTIPART_UPLOAD_TTL_MS` | Devam eden bir çok parçalı yüklemenin sona ermeden önce ne kadar süre bekleyebileceği. | Hayır | `86400000` | `extraEnv` |
| `KURA_MULTIPART_JANITOR_INTERVAL_MS` | Kura'nın eski çok parçalı yüklemeleri ne sıklıkla taradığı. | Hayır | `600000` | `extraEnv` |
| `KURA_BACKFILL_MARGIN_PERCENT` | En yeniden sayılmak üzere, yaşa göre sıralanmış segment halkasının, bir geri doldurma geçişinin ne kadar geriye ulaşacağını sınırlayan oranı. | Hayır | `40` | `config.backfill.marginPercent` |
| `KURA_BACKFILL_READY_RING_PERCENT` | İlk geri doldurma döngüsünü hala çalıştıran bir düğümün kendini hazır olarak raporladığı segment halkası doluluk oranı. | Hayır | Yarısı `KURA_BACKFILL_MARGIN_PERCENT` | `config.backfill.readyRingPercent` |
| `KURA_BACKFILL_BATCH_BYTES` | Bir geri doldurma gövde partisinin oluşturulduğu bayt eşiği ve bir girdinin bağımsız olarak getirildiği boyut. | Hayır | `33554432` | `config.backfill.batchBytes` |
| `KURA_TOKIO_WORKER_THREADS` | Tokio çalışan iş parçacığı sayısı. | Hayır | Otomatik türetilmiş | `extraEnv` |
| `KURA_OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | OTLP iz uç noktası. İzlemeyi devre dışı bırakmak için boş bırakın. | Hayır | Devre dışı | `config.telemetry.otlpTracesEndpoint` |
| `KURA_OTEL_SERVICE_NAME` | OpenTelemetry hizmet adı. | Evet | Varsayılan yok | Helm'deki Pod adı |
| `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | OpenTelemetry dağıtım ortamı. | Evet | Varsayılan yok | `config.telemetry.deploymentEnvironment` |
| `KURA_SENTRY_DSN` | Panic ve hata raporlaması için Sentry DSN'si. | Hayır | Devre dışı | `extraEnv` veya `extraEnvFrom` |
| `KURA_NODE_COUNTRY` | Düğümün çalıştığı veri merkezinin ISO 3166-1 alpha-2 ülke kodu, dışa aktarılan izlere şu şekilde damgalanır `geo.country.iso_code`. | Hayır | Şuradan türetilir `KURA_REGION` ön eki bir ülke kodu olduğunda | `extraEnv` |
| `KURA_NODE_SUBDIVISION` | O veri merkezinin ISO 3166-2 alt bölümü (örn. `US-CA`), şu şekilde damgalanır `geo.region.iso_code`. | Hayır | Ayarlanmamış | `extraEnv` |
| `KURA_AUTH_ENABLED` | İstekte bulunanların geçerli bir Tuist belirteci sunmasını gerektirir. `KURA_AUTH_TUIST_URL` değerini ayarlamak tek başına yetkilendirmeyi etkinleştirir ve bunu `false` olarak ayarlamak özelliği tekrar kapatmaz; yetkilendirme olmadan bir düğüm çalıştırmak için URL'yi tanımsız bırakın. URL tanımsız bırakıldığında, `false` değeri düğümü başlangıç uyarısı olmadan kasıtlı olarak açık tutar ve erişimi olan herkesin önbelleği temizlemesine izin verir. | Hayır | Devre dışı | `auth.enabled` veya `false` için `extraEnv` |
| `KURA_AUTH_TUIST_URL` | Düğümün yetkilendirme yaptığı Tuist sunucusu. Kendi başına yetkilendirmeyi etkinleştirir. | Yetkilendirme etkinleştirildiğinde gereklidir | Varsayılan yok | `auth.tuistUrl` |
| `KURA_AUTH_TUIST_CONNECT_TIMEOUT_MS` | Bu sunucuya yapılan çağrılar için bağlantı zaman aşımı. | Hayır | `500` | `extraEnv` |
| `KURA_AUTH_TUIST_REQUEST_TIMEOUT_MS` | Bu sunucuya yapılan çağrılar için istek zaman aşımı. | Hayır | `1500` | `extraEnv` |
| `KURA_AUTH_JWT_SECRET` | Düğümün kendi başına okuyabileceği ve böylece bir gidiş-dönüşü atlayabileceği belirteçler için paylaşılan gizli anahtar. Hem imzalar hem de doğrular, bu nedenle yalnızca düğüm ve sunucunun aynı güven sınırında olduğu durumlarda kullanın. Kendi altyapısında barındırılan düğümler normalde bunu ayarlanmamış bırakır. | Hayır | Devre dışı | `extraEnv` veya `extraEnvFrom` |
| `KURA_AUTH_JWT_PUBLIC_KEY` | Sunucunun önbellek belirteçlerini imzaladığı anahtar çiftinin açık kısmı, bir veya daha fazla birleştirilmiş PEM bloğu olarak. Bu belirteçleri okur ancak yeni bir belirteç üretemez; internetten erişilebilen bir düğümün sahip olması gereken de budur. Şununla bağdaşmaz `KURA_AUTH_JWT_SECRET`. | Hayır | Devre dışı | `extraEnvFrom` |
| `KURA_AUTH_JWT_ALGORITHM` | Bu anahtar için algoritma: `HS256`, `HS384` veya `HS512` gizli anahtar ile, `ES256` genel anahtar ile. | Hayır | `HS256` gizli anahtar ile, `ES256` genel anahtar ile | `extraEnv` |
| `KURA_AUTH_JWT_ISSUER` | Tokenların taşıması gereken sağlayıcı. | Hayır | İşaretlenmemiş | `extraEnv` |
| `KURA_AUTH_JWT_AUDIENCES` | Tokenların taşıması gereken, virgülle ayrılmış hedef kitleler. | Hayır | İşaretlenmemiş | `extraEnv` |
| `KURA_AUTH_CACHE_MAX_ENTRIES` | Kimlik doğrulama ve yetkilendirme önbelleklerinin her birinde tutulan maksimum kayıt sayısı. | Hayır | `100000` | `extraEnv` |
| `KURA_ENROLL_ON_BOOT` | Her önyüklemede düğümü kontrol düzlemine kaydeder, eş sertifikasını sağlar ve `KURA_TENANT_ID` ve `KURA_PEERS`. | Hayır | Devre dışı | Chart tarafından desteklenmiyor |
| `KURA_CONTROL_PLANE_URL` | Düğümün kaydolduğu Tuist sunucusu. | Kayıt sırasında gerekli | Varsayılan yok | `extraEnv` |
| `KURA_CONTROL_PLANE_CLIENT_ID` | Panoda oluşturulan düğüm kimlik bilgisinin istemci kimliği. | Yetkilendirme, kayıt alma veya kaydetme sırasında gereklidir | Varsayılan yok | `extraEnv` veya `extraEnvFrom` |
| `KURA_CONTROL_PLANE_CLIENT_SECRET` | Eşleştirilen istemci gizli anahtarı `KURA_CONTROL_PLANE_CLIENT_ID`. | Yetkilendirme, kayıt alma veya kaydetme sırasında gereklidir | Varsayılan yok | `extraEnv` veya `extraEnvFrom` |
| `KURA_REGISTRATION_URL` | Düğümün, istemciye bakan uç noktasını duyurarak kayıt heartbeat'lerini gönderdiği mutlak URL. | Tescil sırasında gerekli | Varsayılan yok | `extraEnv` |
| `KURA_ADVERTISED_HTTP_URL` | Kontrol düzleminin istemcilere sağladığı, istemciye yönelik önbellek URL'si. Hesaptaki her istemci tarafından erişilebilir olmalıdır. | Tescil sırasında gerekli | Varsayılan yok | `extraEnv` |
| `KURA_REGISTRATION_INTERVAL_MS` | Kayıt heartbeat temposu. Kira süresi, birkaç kaçırılan heartbeat'i kapsayacak kadar geniştir; bu nedenle tek bir kayıp heartbeat uç noktayı düşürmez. | Hayır | `60000` | `extraEnv` |

Dahili eş mTLS'yi etkinleştirirseniz, `KURA_INTERNAL_TLS_CA_CERT_PATH`, `KURA_INTERNAL_TLS_CERT_PATH`, ve `KURA_INTERNAL_TLS_KEY_PATH` birlikte. `KURA_NODE_URL` ve içindeki her değer `KURA_PEERS` ardından kullanmalıdır `https://` dahili eş bağlantı noktası ile.
