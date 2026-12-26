---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "Tuist Runners üzerinde Docker kullanın: konteynerleri oluşturun ve çalıştırın, konteyner işleri, hizmet konteynerleri, özel kayıt defterleri ve görüntüleri işler arasında tutan görüntü önbelleği."
}
---
# Docker {#docker}

Linux çalıştırıcıları kullanıma hazır Docker ile gelir. Her iş, işin sanal makinesi içinde kendi Docker daemon'unu çalıştırır ve `docker` CLI, Buildx ile Compose önceden yüklü gelir. Herhangi bir kurulum adımına ihtiyacınız yoktur ve `sudo` kullanmanız gerekmez.

```yaml
jobs:
  build:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - run: docker build -t my-app .
      - run: docker run --rm my-app ./run-checks.sh
```

> [!NOTE]
> **Yalnızca Linux**
>
> macOS çalıştırıcıları bir Docker daemon'u sağlamaz. Docker daemon'u gerektiren işler için bir Linux <.localized_link href="/guides/features/runners/profiles">profili</.localized_link> kullanın.

## Bir işi konteyner içinde çalıştırma {#running-a-job-in-a-container}

`container` parametresini işinizin çalışması gereken imaja yönlendirin. Tuist bu imajı çeker ve her adımı onun içinde çalıştırır:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    container:
      image: ghcr.io/my-org/android-ci:latest
      credentials:
        username: ${{ github.actor }}
        password: ${{ secrets.GITHUB_TOKEN }}
    steps:
      - uses: actions/checkout@v4
      - run: ./gradlew test
```

## Hizmet konteynerleri {#service-containers}

`services`, GitHub tarafından barındırılan çalıştırıcılardakiyle aynı şekilde çalışır. Hizmetlere, eşleştirilmiş portları üzerinden `localhost` adresinden erişilebilir:

```yaml
jobs:
  test:
    runs-on: tuist-linux
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_PASSWORD: postgres
        ports:
          - 5432:5432
    steps:
      - uses: actions/checkout@v4
      - run: mix test
```

## Özel kayıt defterleri {#private-registries}

Çekme veya gönderme işleminden önce kayıt defterinin kendi oturum açma eylemiyle veya `docker login` ile kimlik doğrulaması yapın:

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

İş düzeyindeki bir `container` için, yukarıdaki örnekteki gibi aynı kimlik bilgilerini bunun yerine `credentials` anahtarı üzerinden iletin.

## Görüntü önbelleği {#image-cache}

GitHub Actions'ta her depo, işler arasında bir Docker görüntü önbelleği tutar. Bir
iş, deponun önceki işlerinin
çektiği ve oluşturduğu görüntüler ve derleme önbelleğiyle başlar, böylece iş konteynerleri, hizmet konteynerleri, `docker pull` ve
`docker build` onları indirmek veya yeniden oluşturmak yerine katmanları yeniden kullanır.

Önbellek, bir depo Docker kullanan bir işe sahip olduğunda bağlanır. O ilk iş
boş başlar ve ondan sonraki işler önbelleği alır. Fork pull request'leri asla
almaz.

### Önbelleği hangi işler kaydeder {#which-jobs-save-the-cache}

Yalnızca deponun
varsayılan dalındaki başarılı push, schedule ve manual-dispatch işleri değişikliklerini görüntü önbelleğine kaydeder. Pull request işleri ve diğer dallardaki işler dahil diğer tüm işler kaydedilmiş önbellekten başlar ancak
değişiklikleri atılır. Bu,
değişiklikleri atılır. Bu, ... için olandan daha dardır
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">önbellek birimleri</.localized_link>:
 için daha dardır; görüntü önbelleğini kaydeden bir iş, onu yazan Docker arka plan programını kontrol eder, bu nedenle
yalnızca varsayılan dal işlerinin, sonraki her işin çalıştırdığını değiştirmesine güvenilir.

Runner profili hangi dalların kaydedeceğini sınırlar ve **Varsayılan
dal**, seçeneğini kapatırsa hiçbir iş görüntü önbelleğini kaydetmez. İki varsayılan dal işi
aynı anda bittiğinde, görüntüleri kaydedilmiş önbellekte birleştirilir.

### Neler aktarılır {#what-carries-over}

Görüntü katmanları ve derleme önbelleği aktarılır; etiketler aktarılmaz. Her işin sonunda,
Tuist, önbelleğe alınan görüntülerin kayıt defteri etiketlerini ve tüm konteynerleri, birimleri ve
ağları kaldırır. Bir görüntüyü kullanan sonraki bir iş, etiketin neye işaret ettiğini o işin kimlik bilgileriyle hala kayıt defterine sorar ve
yalnızca daha önce sahip olmadığı katmanları indirir. Önceki bir işin oluşturduğu bir görüntüyü kullanmak için onu yeniden oluşturun:
önbellek sayesinde, değişmeyen adımlar
derleme önbelleğinden gelir.

### Sınırlar {#limits}

- Her deponun kaydedilmiş önbelleği yaklaşık **26 GB**, ile sınırlıdır; bunun
  derleme önbelleği en fazla yaklaşık **10 GB**. kullanır. Önbellek dolduğunda, en uzun süredir kullanılmayan
  görüntüler önce kaldırılır.
- Hiçbir işin **14 gün** içinde çekmediği, çalıştırmadığı veya oluşturmadığı görüntüler kaldırılır.
- Hiçbir işin ... süredir kullanmadığı bir önbellek **7 gün** süresi dolar ve bir sonraki iş başlar
  boş.
- Bir iş, daha yeni bir kopya henüz kendi
  runner'ına ulaşmadığında biraz daha eski bir kopyadan başlayabilir.

İmaj önbellekleri faturalandırılan önbellek depolama alanına dahil edilmez. Şu şekilde görünürler **İmaj
önbellek** altındaki **Runners → Volumes**, buradaki **Görüntüler** sekmesi önbellekte
nelerin tutulduğunu listeler ve yöneticiler bunları silebilir. Önbelleği kapatmak için çalıştırıcı
profilini altındaki **Runners → Profiles** ve kapatın **Görüntü önbelleği**.

### Görüntü oluşturma {#building-images}

Derlemelerin görüntü önbelleğini kullanması için varsayılan `docker` sürücüsüyle derleyin. Çalıştırın
`docker build` doğrudan veya `docker/build-push-action` kullanmadan
`docker/setup-buildx-action` veya `driver: docker` ile:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

Görüntü işin görüntü deposuna kaydedildiğinden `load: true` gerektirmez. Yapmayın
`cache-from: type=gha` veya `cache-to: type=gha` ayarlamayın: `docker` sürücüsü
bunları desteklemez ve görüntü önbelleği katmanları zaten saklar.

`docker/setup-buildx-action` varsayılan olarak bir `docker-container` oluşturucusu oluşturur.
Bu oluşturucu önbelleğini her iş için yeni bir ada sahip bir konteynerde tutar, bu nedenle
her seferinde boş başlar ve görüntü önbelleğini kullanmaz. Yalnızca
`docker` sürücüsünün eksik kaldığı çoklu platform derlemeleri gibi ihtiyaçlarınız varsa kullanın ve bir kayıt defteriyle veya
bir kayıt defteriyle veya `gha` önbelleğiyle eşleştirin.

Bir derleme içindeki bağımlılık indirmeleri ve derleyici önbellekleri için BuildKit önbellek
bağlamalarını kullanın. İçerikleri, bir adımın girdisi
değişse bile derleme önbelleğinde korunur, bu nedenle bir bağımlılığı değiştirmek diğerlerinin yeniden indirilmesine yol açmaz:

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

Önbellek bağlamaları 10 GB'lık derleme önbelleği limitine dahildir.

## İmaj çekme işlemleri {#image-pulls}

Docker Hub çekme işlemleri, Tuist tarafından işletilen bir pull-through önbelleği üzerinden sunulur, böylece işler Docker Hub'ın anonim hız sınırını tüketmez. Diğer kayıt defterlerinden gelen imajlar doğrudan çekilir.

Yerel işlerdeki veya konteyner işlerindeki kalıcı bağımlılık dizinleri için <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimleri kılavuzuna</.localized_link> bakın.
