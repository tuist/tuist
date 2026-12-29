---
{
  "title": "Özel görüntüler",
  "titleTemplate": ":title · Runner'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Linux runner işlerini, sandbox'ları ve ajan oturumlarını kendi görüntünüzde çalıştırın: herkese açık bir OCI görüntüsü veya Dockerfile kaydedin, derleyin ve profiller ile ajan ortamlarında seçin."
}
---
# Özel görüntüler {#custom-images}

Özel bir görüntü, <.localized_link href="/guides/features/runners/images">Tuist Linux görüntüsünün</.localized_link> yerini alır; böylece işler ve ajan oturumları, her çalıştırmada kurmak yerine araç zincirleriniz zaten kurulu olarak başlar. Tek bir görüntü üç yerde kullanılır:

- **Linux runner profilleri** Profilin çalıştırdığı her iş görüntüyü başlatır.
- **Linux sandbox'ları** Bir sandbox, varsayılan şablon yerine görüntüyü başlatabilir.
- **Linux ajan ortamları** Bir Claude, Claude Code veya Gemini ortamının yeni oturumları görüntüyü başlatır.

> [!NOTE]
> Özel görüntüler erken erişim aşamasındadır. [İletişime geçin](mailto:contact@tuist.dev) hesabınız için etkinleştirmek üzere. Bunları yönetmek bir hesap yöneticisi gerektirir.

## Görüntü kaydet {#register}

Bir görüntü iki kaynaktan birinden gelir:

- **Herkese açık bir OCI görüntüsü** `docker.io` veya `ghcr.io` üzerinde, etiket veya SHA-256 özeti ile, örneğin `ghcr.io/acme/ci:2026-12`. Kimlik bilgileri olmadan çekilebilir olmalı ve `linux/amd64` için derlenmiş olmalıdır. Tuist, kaydettiğinizde kayıt defterinin sağladığı özete bir etiketi çözer; böylece etiket güncellendiğinde imaj içeriği sizin haberiniz olmadan değişmez.
- **Bir Dockerfile** 64 KiB'a kadar. Tuist bunu yalıtılmış bir sanal makinede derler ve sonucu kendi kayıt defterinde saklar. Derlemenin bağlamı yoktur, bu nedenle `COPY` ve `ADD` yerel dosyaları okuyamaz; bunun yerine ihtiyacınız olanı `RUN` ile çekin.

### Gereksinimler {#requirements}

Her iki durumda da, tamamlanan imajın Tuist'in işleri ve oturumları çalıştırmak için ihtiyaç duyduğu araçlara sahip olması gerekir:

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` ve `resize2fs`
- 1000 ID'sine sahip bir kullanıcı ve grup
- dağıtımların sunduğu gibi `/etc/sudoers.d` dizinini içeren bir `/etc/sudoers` dosyası

Minimal temel imajlarda bunlardan bazıları eksik olabilir. Standart `ubuntu:24.04` imajında kullanıcı mevcut ancak araçlar eksiktir; bu nedenle bu Dockerfile iyi bir başlangıç noktasıdır:

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

1000 kullanıcısı olmayan bir temel imajda, `RUN useradd --create-home --uid 1000 user` komutuyla bir tane ekleyin. Bir şey eksik olduğunda, derleme başarısız olur ve eksik olanı belirtir.

Şuradan kaydedin: **Görüntüler** hesabınızın panosundan veya CLI'dan:

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

Kaydetmek hiçbir şeyi çekmez veya derlemez. Bir hesap en fazla 20 görüntüye sahip olabilir.

## Görüntüyü derle {#build}

Derleme, görüntüyü runner'ların ve sandbox'ların başlattığı bir diske dönüştürür. Bir Dockerfile için Tuist önce önceki derlemelerden hesabınızın derleme önbelleğini yeniden kullanarak Dockerfile'ı derler. Ardından Tuist, kodunu çalıştırmadan görüntüyü dönüştürür.

```bash
tuist runner image build <image-id>
```

Bir derleme genellikle birkaç dakika sürer. Görüntünün **Derlemeler** sekmesi en son derlemeleri durumları ve süreleriyle listeler ve her derlemenin **Günlük** sekmesi çalışırken Dockerfile derlemesinin çıktısını akış olarak gösterir ve bittikten sonra saklar. CLI'dan:

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

Dockerfile başarısız olduğunda, kaynak anonim olarak çekilemediğinde, imaj <.localized_link href="/guides/features/runners/custom-images#requirements">gereksinimlerde</.localized_link> belirtilen bir öğeyi karşılamadığında veya boyutu 8 GiB'tan büyük olduğunda derleme başarısız olur. Derleme genel görünümü bunun nedenini gösterir.

## Görüntüyü kullan {#use}

Dönüştürülmüş bir görüntüyü şu yerlerde seçin:

- **Bir Linux runner profilinde**, profilin **Görüntü** alanında veya `tuist runner profile update <profile> --image <image-id>` ile. Profili hedefleyen işler görüntüyü başlatır. `--clear-image`, profili Tuist görüntüsüne döndürür.
- **Bir Linux ajan ortamında**, Claude veya Gemini entegrasyon sayfasındaki satırında veya `tuist sandbox environment update <environment-id> --image <image-id>` ile. Yeni oturumlar görüntüyü başlatırken, zaten bir sandbox'a sahip olan oturumlar kendi sandbox'larını korur. `--clear-image`, ortamı varsayılan şablona döndürür. `tuist sandbox environment list`, her ortamın hangi görüntüyü başlattığını gösterir.

Görüntünün **Genel Bakış** sekmesi, zaman içinde bundan başlatılan runner işlerinin ve sandbox'ların sayısını ve onu kullanan profil ile ortam sayısını gösterir.

## Güncelle {#update}

Bir imajı değiştirmek için yenisini kaydetmek yerine mevcut olanı güncelleyin. Profiller ve ortamlar, ad ve ID üzerinden onu işaretlemeye devam eder:

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

Güncelleme derlenirken imaj mevcut sürümünü çalıştırmaya devam eder. Güncelleme dönüştürüldüğünde yeni işler ve oturumlar onu kullanır. Güncelleme başarısız olursa hiçbir şey değişmez.  **Sürümler** sekmesi veya `tuist runner image versions <image-id>` komutu, imajın çalıştırdığı sürümleri listeler ve mevcut olanı işaretler.

Hiç dönüştürülmeyen bir imaj, örneğin ilk derlemesi başarısız olduğu için, yeni kaynağı yerinde alır. Panoda,  **Düzenle** imajın Dockerfile dosyasını değiştirmek ve yeniden derlemek için kullanın.

## Sil {#delete}

Tuist, derlenmekte olan veya bir runner profili ya da agent ortamı tarafından kullanılan bir imajı silmeyi reddeder ve imajı kullananları belirtir. Önce imajı bu kullanımlardan kaldırın, ardından panodan veya `tuist runner image delete <image-id>` komutuyla silin. Tuist, Dockerfile'dan derlediği imajları kayıt defterinden birkaç saat içinde siler.

## API ve MCP {#api-and-mcp}

Yukarıdaki her şey ayrıca  [Tuist API](https://tuist.dev/api/docs) `/api/accounts/{account_handle}/images` altında ve <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP sunucusunun</.localized_link> hesap imaj araçları aracılığıyla kullanılabilir. Bir imajın `used_by` alanı, onu seçen profilleri ve ortamları listeler. API üzerinden bir profil veya agent ortamındaki imajı temizlemek için boş bir `account_image_id` gönderin..
