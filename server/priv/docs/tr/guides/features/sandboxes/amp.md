---
{
  "title": "Amp",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Amp çalışma alanınızın orb'larını Tuist Sandboxes üzerinde, Linux veya macOS'ta çalıştırın ya da Tuist Mac eklentisi ile herhangi bir Amp thread'ine Xcode derlemeleri için bir Mac verin."
}
---
# Amp {#amp}

[Amp](https://ampcode.com) her thread'in araçlarını bir [orb](https://ampcode.com/docs/orbs), thread'in deposunun checkout edildiği bir makinedir. Tuist, Amp çalışma alanınızın [kendi sunucusunda barındırılan orb sağlayıcısı](https://ampcode.com/docs/orbs/self-hosted)olabilir: bunu seçen her thread, kendi Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>'ında, Linux veya macOS üzerinde çalışır. Kendiniz hiçbir şey çalıştırmaz veya barındırmazsınız.

Thread'lerinizi mevcut orb'larında tutmak ve yalnızca Apple platformu kodunu bir Mac üzerinde derlemek, test etmek ve çalıştırmak için [Tuist Mac eklentisini](#remote-mac) kullanın.

## Amp'i Bağlayın {#connect}

Hem Amp çalışma alanının hem de Tuist hesabının yöneticisi olmanız gerekir.

1. Amp'te, çalışma alanınızın **Ayarlar → Orb'lar**, tıklayın **Orb Sağlayıcı Ekle**, ve adını örneğin `tuist` olarak belirleyin. Üyeler sağlayıcıyı bu adla seçer. `aop_live_…` belirtecini kopyalayın; Amp bunu yalnızca bir kez gösterir.
2. Sağlayıcının **Düzenle** iletişim kutusunda, sunmak istediğiniz **Orb türlerini** ekleyin ve varsayılanı seçin. Linux türleri, bellek boyutu olarak [Amp'in kendi orb'larıyla](https://ampcode.com/docs/orbs/sizes-and-costs)aynıdır. Her birine GiB başına çeyrek vCPU garanti edilir ve makinesinde boşta çekirdek olduğunda 16 vCPU'ya kadar çıkabilir (bkz. <.localized_link href="/guides/features/sandboxes#guaranteed-cpu">Garantili CPU</.localized_link>):

   | Tür | Yapı |
   | --- | --- |
   | `linux` | Linux, 8 GiB RAM, 2 garantili vCPU |
   | `linux-tiny` | Linux, 2 GiB RAM, 0,5 garantili vCPU |
   | `linux-small` | Linux, 4 GiB RAM, 1 garantili vCPU |
   | `linux-medium` | `linux` ile aynı |
   | `linux-large` | Linux, 16 GiB RAM, 4 garantili vCPU |
   | `linux-xxlarge` | Linux, 32 GiB RAM, 8 garantili vCPU |
   | `linux-3xlarge` | Linux, 44 GiB RAM, 11 garantili vCPU |
   | `macos` | Varsayılan Xcode ile macOS, 8 vCPU, 8 GiB RAM |
   | `macos-xcode-<version>` | O Xcode ile macOS [Xcode](#xcode), 8 vCPU, 8 GiB RAM |

   Linux türlerinin çalışma alanı 10 GB, macOS türlerinin ise 30 GB'dır.

3. Tuist'te aç **Sandbox'lar** hesabınızın kontrol panelinde, tıklayın **Bağlan** Amp kartında ve belirteci yapıştırın.

Kart, **Bağlandı** durumunu gösterir. Bir Tuist hesabı bir sağlayıcıya hizmet verir. Amp'te sağlayıcıyı kullanabilen herkes, orb'ları bağlı Tuist hesabı üzerinden çalıştırır ve bu hesap üzerinden ücretlendirilir. Durdurmak için **Bağlantıyı Kes** kartındaki düğmeye tıklayın veya Amp'te sağlayıcıyı kapatın.

## Bir thread başlatın {#start-a-thread}

Amp'in yeni thread oluşturucuda **Orb**, altındaki Tuist sağlayıcıyı seçin **Self-Hosted**, ve bir tür seçin; örneğin `linux`'tan daha azına ihtiyaç duyan bir depo için `linux-small` veya daha fazlasına ihtiyaç duyan bir depo için `linux-large` seçin. Amp CLI'den:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos
```

Bir thread, ömrü boyunca orb türünü korur. Bir tür belirtilmezse, sağlayıcının varsayılan türünü alır. Her yeni thread için aynı türü kullanmak üzere, sağlayıcıyı ve türünü altındaki **Varsayılan Orb** altındaki Amp'in **Ayarlar → Orb'lar**.

### Bir Xcode seçin {#xcode}

`macos`, varsayılan <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> sürümünü çalıştırır. Farklı bir sürüm için, noktaları tire ile değiştirerek adlandırılmış bir orb türü ekleyin: `macos-xcode-26-1-1` Xcode 26.1.1'i, `macos-xcode-27-0` ise Xcode 27.0'ı çalıştırır. Depolarınızın sabitlediği her Xcode için bir tane ekleyin ve diğer türlerde olduğu gibi her thread için seçin:

```bash
amp -ox "Fix the failing snapshot tests" --orb-provider tuist --orb-size macos-xcode-26-1-1
```

Tuist'in sunmadığı bir Xcode türü, yeni bir orb başlatıldığında hata verir. Tuist'in o Xcode sürümünü sunmayı bırakmasından sonra bile, üzerinde zaten başlatılmış olan bir orb çalışmaya devam eder.

Amp, depoyu klonlar, `.agents/setup` betiğinizi çalıştırır ve her orb için yaptığı gibi Git kimlik bilgilerini ayarlar. Her orb ayrıca hesabınızın Tuist <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> de okuyabilir.

## Duraklatma ve saklama {#retention}

Bir thread boşta kaldığında, Amp orb'unu duraklatır. Bir sonraki mesaj, dosyaları bozulmadan onu devam ettirir.

- **Linux:** Çalışan süreçler duraklatma işleminden sağ çıkar. Uzun süre duraklatılan bir orb arşiv depolamaya taşınır ve bir sonraki mesajda, genellikle belleği ve çalışan süreçleriyle birlikte geri yüklenir. Geri yükleme işlemi önce depolanan belleği indirdiği için onlarca saniye sürebilir. Linux orb'ları, Amp thread'in orb'unu silene kadar dosyalarını korur.
- **macOS:** 7 gün boyunca duraklatılmış veya hata durumunda olan bir orb silinir. Thread'in bir sonraki mesajı yeni bir orb başlatır ve Amp `.agents/setup` betiğini tekrar çalıştırır. Bir makinedeki ilk macOS orb'u Amp CLI'yi kurar, bu nedenle başlaması iki dakikaya kadar sürebilir.

Amp tarafından duraklatılmadan boşta kalan bir orb, örneğin bir duraklatma hiç ulaşmadığı için, on dakika sonra neredeyse hiç CPU kullanımı olmadan duraklatılır.

## Herhangi bir Amp thread'inden bir Mac sidecar kullanın {#remote-mac}

Tuist Mac eklentisi, thread çalıştığı yerde çalışmaya devam ederken (örneğin Amp'in kendi Linux orb'larından birinde), bir Amp thread'ine Xcode, iOS simülatörleri ve Homebrew içeren bir macOS sandbox'ı sağlar. Amp'ten işi isteyin, ihtiyaç duyduğunda bir Mac başlatacaktır:

> Ayarlar ekranına karanlık mod geçişi ekleyin, uygulamayı iOS Simülatöründe çalıştırın ve bana bir ekran görüntüsü gösterin.

Amp, kodu çalıştığı yerde düzenlemeye devam eder. Mac'teki her komuttan önce, eklenti `tuist sandbox sync` komutunu çalıştırır; bu komut Git'in yoksaymadığı dosyaları, işlenmiş olup olmadıklarına bakılmaksızın kopyalar ve sonrasında yalnızca değişenleri kopyalar. Mac'in oluşturduğu derleme ürünleri ve diğer yoksayılan dosyalar orada kalır, böylece derlemeler artımlı olmaya devam eder. Eklenti bu araçları ve Amp'e bunları ne zaman ve nasıl kullanacağını söyleyen bir `remote-mac` yeteneği ekler:

| Araç | Ne yapar |
| --- | --- |
| `tuist_mac_start` | İleti dizisinin Mac'ini oluşturur veya yeniden kullanır ve senkronize eder |
| `tuist_mac_shell` | Senkronize eder, ardından Mac'te bir komut çalıştırır |
| `tuist_mac_screenshot` | İleti dizisinde simülatörü veya ekranı gösterir |
| `tuist_mac_download` | Derlenmiş bir `.app` gibi bir dosyayı geri kopyalar |
| `tuist_mac_stop` | İleti dizisinin Mac'ini siler |

Mac, Tuist CLI'ye sahiptir ve mise aracılığıyla bir sürüm sabitlediğinde projenin kendi sürümünü çalıştırır; `tuist_mac_shell`, mise'ın shim'lerini `PATH`'in en başına koyar. Mac'teki her komut, Tuist 4.218.0 veya sonraki bir sürümle kendi başına <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">hesabınızın önbelleğinde oturum açar</.localized_link>; 4.215.0 ile 4.217.x sürümleri arasında Amp önce `tuist auth login` komutunu çalıştırır.

Bir thread tek bir Mac kullanır. Amp, `tuist_mac_start` komutuna, depoda `.xcode-version` dosyasında olduğu gibi sabitlenmiş <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> sürümünü iletir; ayrıca siz de bir sürüm belirtebilirsiniz ("Xcode 26.1.1 kullan"); aksi takdirde Mac, deponun <.localized_link href="/guides/features/sandboxes#repository-toolchain">`tuist.toml` içinde sabitlediği</.localized_link> Xcode ve macOS sürümlerini, o da yoksa varsayılan sürümleri kullanır. Mac, Xcode kurulumunu korur; bu nedenle sürüm değiştirmek, mevcut Mac'i durdurup yenisini başlatmak anlamına gelir. Tuist, Mac boştayken onu duraklatır ve bir sonraki komutla yeniden başlatır. Amp, görev tamamlandığında Mac'i siler; geride kalan ve duraklatılmış bir Mac ise 30 gün sonra silinir. Mac'ler, diğer tüm sandbox'lar gibi Tuist hesabınıza dahil edilir.

### Kurulum {#remote-mac-setup}

1. **Eklentiyi yükleyin.** Tek bir dosyadır, [`tuist-mac.ts`](https://github.com/tuist/tuist/blob/main/.amp/plugins/tuist-mac.ts). Amp çalışma alanınızdaki herkesin kullanabilmesi için, bir çalışma alanı yöneticisi bir ileti dizisinde Amp'e şunu sorar:

   > Add https://raw.githubusercontent.com/tuist/tuist/main/.amp/plugins/tuist-mac.ts to our workspace plugins.

   Amp bunu çalışma alanının [eklenti deposuna](https://ampcode.com/docs/customize/global-plugins-and-skills) işler ve push etmeden önce sorar. Yalnızca kendiniz için yüklemek isterseniz bunun yerine "my personal plugins" diye sorun veya yalnızca orada kullanmak için dosyayı bir depoda `.amp/plugins/tuist-mac.ts` olarak kaydedin. Eklenti bir kopyadır: güncellemek için Amp'ten aynı URL'deki en son sürümle değiştirmesini isteyin.
2. **Tuist CLI'yi yükleyin** Amp'in çalıştığı yere. Orb'larda, deponun [`.agents/setup`](https://ampcode.com/docs/orbs/customizing) betiğine ekleyin, örneğin `mise use -g tuist@latest` veya `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist`.
3. **CLI'nin hesabınızın sandbox'larını kullanmasına izin verin.** Orb'larda, Amp çalışma alanınızı <.localized_link href="/guides/server/authentication#amp-orbs">Amp orb'ları</.localized_link>nde açıklandığı gibi Tuist hesabınıza bağlayın. Orb'lar ardından sandbox'lara erişimle kendi kendilerine oturum açar. Linux makinesindeki Amp CLI gibi başka yerlerde, bir hesap üyesi olarak `tuist auth login` komutunu çalıştırın veya `TUIST_MAC_TOKEN`'ı `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> olarak ayarlayın; Mac'in önbelleği kullanması için buna `ci` de ekleyin. Eklenti, `TUIST_TOKEN` yerine `TUIST_MAC_TOKEN`'ı CLI'ye iletir, bu nedenle orb'larınız zaten bu kapsama sahip olmayan bir `TUIST_TOKEN` içeriyorsa onu da ayarlayın.
4. **Hangi hesabın kullanılacağını belirtin**, eğer depoda `project = "<account>/<project>"` içeren bir `tuist.toml` yoksa. Linux'ta CLI hesabı `Tuist.swift`'ten okuyamaz. Amp projenizin ortam değişkenlerinde `TUIST_MAC_ACCOUNT`'ı hesap adınıza ayarlayın. Bu olmadan Amp, hesabı `Tuist.swift`'teki `fullHandle`'den `tuist_mac_start`'a iletir.

CLI Mac'e yalnızca `tuist.dev` üzerinden ulaşır, bu nedenle ağ erişimini kısıtlayan bir ortamın yalnızca bu etki alanına izin vermesi gerekir. `PATH`'te olmayan bir CLI kullanmak için `TUIST_MAC_CLI`'yi yoluna ayarlayın.

Claude Code veya Cursor gibi Amp eklentilerini desteklemeyen ajanlar, <.localized_link href="/guides/features/sandboxes#coding-agents">Kodlama ajanları için Mac sidecar</.localized_link> bölümünde açıklandığı gibi Tuist MCP sunucusu ve CLI aracılığıyla aynı şekilde yararlanabilir..

### Amp'in macOS Satellites yerine Tuist Mac'lerini kullanın {#remote-mac-satellites}

Amp'in ayrıca kendi bulut Mac'leri de vardır, [macOS Satellites](https://ampcode.com/docs/orbs/mac), bekleme listesine katılan çalışma alanları için beta aşamasındadır. Bir ileti dizisi her ikisini de başlatabildiğinde, Amp'in yerleşik talimatları macOS işini kendi uydularına gönderir, bu nedenle eklentiyi nadiren seçer. İleti dizilerinin Tuist Mac'lerini kullanmasını sağlamak için şunlardan birini yapın:

- **macOS Satellites'i kendiniz için kapatın.** Her üye bunları **Mac Satellites** altındaki Amp'in [Ayarlar → Deneysel Özellikler](https://ampcode.com/settings/experimental-features).
- **Çalışma alanı için kapatın.** Çalışma alanınızın orb'ları [Tuist üzerinde çalıştığında](#connect), bir çalışma alanı yöneticisi şunu ayarlayabilir **Orb'ların Çalıştığı Yer** şuraya **Yalnızca Kendi Sunucunuz** Amp'in çalışma alanı ayarlarında, altında **Orbs**. Böylece aracılar Amp tarafından barındırılan uyduları başlatamaz, ancak üyeler de Amp'in yerleşik orb'larını kullanamaz. Bu nedenle bu işlemi yalnızca tüm iş parçacıklarınız kendi orb sağlayıcılarınızda çalışıyorsa yapın.
- **Tuist Mac'lerini isteyin.** İstem metnine veya Amp'in çalışma alanı ayarlarında yer alan çalışma alanı aracı yönergelerinize "macOS işleri için macOS Uyduları yerine `tuist_mac_*` araçlarını kullanın." ifadesini ekleyin, böylece her iş parçacığı buna uyar.
