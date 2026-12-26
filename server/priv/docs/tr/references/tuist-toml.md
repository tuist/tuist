---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · Referanslar · Tuist",
  "description": "tuist.toml yapılandırma dosyası biçimi için referans."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml`, derleme sisteminden bağımsız bir yapılandırma dosyasıdır ve `Tuist.swift` dosyasının bir evrimidir. `Tuist.swift`'in aksine Swift gerektirmez, bu da onu herhangi bir platformda ve derleme sisteminde kullanılabilir kılar. Swift'in mevcut olmadığı Linux tabanlı CI runner'ları gibi ortamlar veya tam bir `Tuist.swift` bildirimi olmadan yalnızca sunucuyla ilgili ayarları yapılandırmanız gerektiğinde idealdir.

Tuist, `tuist.toml` dosyasını geçerli çalışma dizininden yukarıya doğru dizin hiyerarşisinde gezinerek arar ve ilk eşleşmede durur. Bu, dosyayı projenizin kök dizinine yerleştirip Tuist komutlarını herhangi bir alt dizinden çalıştırabileceğiniz anlamına gelir.

## Desteklenen anahtarlar {#supported-keys}

| Anahtar | Tür | Gerekli | Varsayılan | Açıklama |
| --- | --- | --- | --- | --- |
| `project` | `String` | Evet | — | Projenizin tam tanıtıcısı (ör. `"tuist/tuist"`). |
| `url` | `String` | Hayır | `https://tuist.dev` | Tuist sunucusunun URL'si. |

### Ağ {#network}

`[network]` tablosu, Tuist'in giden HTTP bağlantılarını nasıl kuracağını yapılandırır.

| Anahtar | Tür | Gerekli | Varsayılan | Açıklama |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | Hayır | `true` | `true` olduğunda, Tuist `HTTPS_PROXY` tarafından tanımlanan proxy'yi kullanır/Varsa `HTTP_PROXY`. <.localized_link href="/guides/integrations/http-proxy">HTTP proxy kılavuzuna</.localized_link> bakın. |
| `ca_certificate` | `String` | Hayır | — | Sistem kök deposunun üzerine güvenilecek bir PEM veya DER CA sertifika paketi yolu, örneğin özel bir CA kullanan kendi kendine barındırılan bir sunucu için. `TUIST_CA_CERTIFICATE` ortam değişkeni önceliklidir. <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">özel bir CA sertifikasına güvenme</.localized_link> bölümüne bakın. |

### Sandbox {#sandbox}

`[sandbox.macos]` tablosu, aracıların depo için oluşturduğu <.localized_link href="/guides/features/sandboxes#ready-macs">hazır Mac'leri</.localized_link> hazırlar. Tuist bunu GitHub veya GitLab'daki deponun varsayılan dalının kök dizinindeki `tuist.toml` dosyasından okur, bu nedenle birleştirildiğinde yürürlüğe girer.

| Anahtar | Tür | Gerekli | Varsayılan | Açıklama |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | Hayır | — | Depo köküne göre göreli olan ve bir oluşturucu Mac'in deponun Mac'lerinin önyükleme yaptığı anlık görüntüyü kaydetmeden önce varsayılan dalın klonunda çalıştırdığı yürütülebilir dosya. |
| `boot` | `String` | Hayır | — | Depo köküne göre göreli olan ve deponun Mac'lerinin her birinin soğuk önyüklemeden sonraki ilk komutundan önce kullanıcısı olarak çalıştırdığı yürütülebilir dosya. |
| `xcode` | `String` | Hayır | — | Deponun Mac'lerinin ve ön derlemelerinin herhangi birini belirtmediklerinde kullandığı, `"27.2"` gibi tam <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> sürümü. Belirtilmezse varsayılan Xcode kullanılır. |
| `os` | `String` | Hayır | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS sürümü</.localized_link>, örneğin `"macos-26"`, depo Mac'lerinin ve ön derlemelerin herhangi bir sürüm belirtmediklerinde çalıştırdığı sürümdür. Bu belirtilmezse, Xcode görüntüsünün üzerinde bulunduğu macOS sürümünü çalıştırırlar. |

Tuist'in sunmadığı bir `xcode` ve `os` çifti, depo için bir Mac veya ön derleme oluşturulduğunda <.localized_link href="/guides/features/sandboxes#repository-toolchain">reddedilir</.localized_link>. Tuist'in ne sıklıkla yeni bir ön derleme çalıştırdığı burada ayarlanmaz: her ön derleme faturalandırıldığından, hesap proje ayarlarından bir <.localized_link href="/guides/features/sandboxes#prebuild-schedule">zamanlama belirler</.localized_link>.

## Örnek {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## Yapılandırma önceliği {#configuration-precedence}

Aynı ayar birden fazla yerde tanımlandığında, Tuist bunu aşağıdaki öncelik sırasını (yüksekten düşüğe) kullanarak çözer:

1. **CLI bayrakları**
2. **Ortam değişkenleri**
3. **Tuist.swift**
4. **tuist.toml**
5. **Varsayılanlar**

