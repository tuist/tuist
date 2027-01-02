---
{
  "title": "T3 Code",
  "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "T3 Code'u Tuist Linux ve macOS sandbox ortamlarında çalıştırın; bu ortamlar T3 Code'da Tuist Linux ve Tuist macOS olarak görünür."
}
---
# T3 Code {#t3-code}

Çalıştır [T3 Code](https://t3.codes) Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> ortamlarında çalışır, böylece ajanlarınız ve thread'leri bilgisayarınız yerine sizin yönettiğiniz makinelerde barınır. T3 Code'da bunlar şu şekilde görünür: **Tuist Linux** ve **Tuist macOS**, kendi bilgisayarınızın yanında yer alır ve bir thread başlattığınızda birini seçersiniz. Linux sandbox'ı <.localized_link href="/guides/features/sandboxes#persistent">kalıcıdır</.localized_link>: bağlı bir T3 Code penceresi yokken uyur ve T3 Code'u tekrar açtığınızda uyanır. Mac, Xcode gerektiren işler içindir.

## Gereksinimler {#requirements}

- Bilgisayarınızda Node.js 22.19 veya üzeri.
- T3 Code masaüstü uygulaması veya herhangi bir tarayıcı.
- Sandbox'ları olan bir Tuist hesabı. `tuist auth login` ile oturum açın veya `TUIST_TOKEN` değişkenini `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> olarak ayarlayın.

## Masaüstü uygulamasına sandbox ekleme {#ssh}

Masaüstü uygulaması diğer makinelere SSH üzerinden bağlanır ve Tuist sandbox'ları bu tür makineler olarak çalışır. Bunu bir kez çalıştırın:

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

`t3-code-<your handle>` adında kalıcı bir Linux sandbox'ı ve `t3-code-<your handle>-macos` adında bir Mac oluşturur, `tuist-linux` ve `tuist-macos` ana bilgisayarlarını `~/.ssh/config` ayarlarınıza ekler ve her birine bağlanarak çalışıp çalışmadığını doğrular. İlk seferinde `ssh` ana bilgisayar anahtarını kabul etmenizi ister ve SSH anahtarınız henüz Tuist profilinizde değilse eklemeniz için bir bağlantı gösterir; <.localized_link href="/guides/features/sandboxes#ssh">SSH ile Bağlan</.localized_link> karşılaştırmanız gereken parmak izini içerir.

Ardından, T3 Code'da **Ayarlar > Ortamlar**, seçin **Ortam ekle > SSH** ve `tuist-linux` veya `tuist-macos` seçin. T3 Code, sandbox'a sunucusunu kurar ve başlatır ve SSH bağlantısı üzerinden ona ulaşır, böylece hiçbir şey herkese açık değildir ve bir eşleştirme bağlantısı yoktur.

- **Sandbox, T3 Code bağlıyken uyanık kalır**, ve bunun için ödeme yaparsınız. Bağlantıyı kestikten sonra, boştayken duraklar.
- **T3 Code bağlandığında onu uyandırır**, hem Linux hem de macOS'te. Bir süredir uyku modunda olan bir Mac'in geri yüklenmesi birkaç dakika sürebilir.
- **T3 Code'dan çıkmak, sandbox'taki sunucusunu**, ve orada onunla birlikte çalışan ajanları durdurur. Thread'ler ve dosyalar kalır. Siz çıktıktan sonra ajanların çalışmaya devam etmesini sağlamak için bunun yerine aşağıdaki gibi bir bağlantıyla T3 Code'u açın.

`--platform`, `--name`, `--retention-days` ve `--account`, `open` için çalıştıkları gibi çalışır. Başka bir ada sahip bir sandbox, `tuist-linux-my-app` gibi bir ana bilgisayar alır..

## T3 Code'u bir bağlantıyla açma {#open}

Bir tarayıcı, bir telefon veya T3 Code'dan çıktıktan sonra çalışmaya devam eden ajanlar için, sandbox'ta sunucuyu çalıştırın ve onunla eşleşin:

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

İlk çalıştırmada, `t3-code-<your handle>` adında kalıcı bir Linux sandbox'ı ve `t3-code-<your handle>-macos` adında bir Mac oluşturur, her ikisine de T3 Code'u kurar ve sunucularını başlatır; bu işlem yaklaşık yarım dakika sürer. Ardından, her biriyle eşleştirilmiş T3 Code uygulamasını açar. Ayrıca bunun yerine bir tarayıcı eşleştirmek için bağlantıları yazdırır. Her eşleştirme bağlantısı yalnızca bir kez çalışır. Varsayılan olan `--platform linux` veya `--platform macos` yalnızca birini açar.

Tekrar eşleştirmek için başka bir cihazda veya bir eşleştirmeyi kaldırdıktan sonra tekrar çalıştırın. Aynı sandbox'ları ve sunucuları yeniden kullanır ve bir iki saniye sürer.

Birden fazla Tuist hesabına bağlıysanız `--account <handle>` ekleyin veya `TUIST_ACCOUNT_HANDLE` değişkenini ayarlayın. Diğer seçenekler:

- `--name <name>`, proje başına bir tane gibi başka bir sandbox kullanır. `--platform all` ile Mac, sonuna `-macos` eklenmiş adı alır. 0.4.1'e kadar olan sürümler sandbox'lara `t3-code` ve `t3-code-macos` adlarını veriyordu; kullanmaya devam etmek için bu adı aktarın veya oluşturduğunuz birini silin.
- `--retention-days <days>`, Linux sandbox'ı uyanmadan belirtilen gün sayısı kadar uyuduktan sonra siler.
- `--restart`, çalışmakta olan bir T3 Code sunucusunu yeniden başlatır, örneğin yeni ajan kimlik bilgileri vermek için. Eşleştirilmiş istemciler eşleşik kalmaya devam eder.
- `--no-open` yalnızca bağlantıları yazdırır ve `--json` bunları JSON olarak yazdırır.

## Ajanlarınızda oturum açma {#agents}

Yeni bir sandbox'ta oturum açmış bir ajan bulunmadığından T3 Code sizden bir tane yapılandırmanızı ister. Şunu seçin: **Yapılandır** T3 Code ayarlarında Claude, Codex veya başka bir ajanın yanındaki seçeneği kullanın ve oradan oturum açın; bu, sandbox'ta da bilgisayarınızda olduğu gibi çalışır.

`open` ile Claude için bunu atlamak üzere, `open` komutunu çalıştırmadan önce `ANTHROPIC_API_KEY` veya bir Claude aboneliği için `claude setup-token` komutunun yazdırdığı `CLAUDE_CODE_OAUTH_TOKEN` değişkenini ayarlayın. Tuist bunu başlattığı T3 Code sunucusuna iletir ve saklamaz, ancak [kuruluşunuzdaki diğer üyeler bunu sandbox içinde okuyabilir](#security) varsayılan olarak. Zaten çalışmakta olan bir sunucuya iletmek için `--restart` ekleyin. T3 Code, `OPENAI_API_KEY` değişkenini yok sayan kendi Codex kopyasını çalıştırır, bu nedenle Codex'e T3 Code içinden giriş yapın.

## Bir bağlantıyla uyku ve uyanma {#sleep}

Linux için:

- **T3 Code'u kapatmak sandbox'un uyku moduna geçmesini sağlar.** Herhangi bir T3 Code penceresi bağlıyken sandbox uyanık kalır ve bunun için ödeme yaparsınız. Tüm pencereler kapatıldığında duraklar ve birkaç saat sonra belleği ve dosyaları depolamaya taşınır.
- **T3 Code'u açmak onu uyandırır.** Duraklatılmış bir sandbox bir saniyeden kısa sürede yanıt verir; depolamadaki ise yaklaşık 15 saniyede yanıt verir. T3 Code sunucusu her iki durumda da çalışmaya devam eder, iş parçacıkları ve ajanları bıraktığınız yerde kalır.
- **Her seferinde en fazla 24 saat çalışır.** 24 saat boyunca duraklama olmadan geçerse, T3 Code açık olsa bile sandbox duraklar ve bir sonraki istek onu uyandırır.

macOS için:

- **Mac, T3 Code'u 6 saat boyunca çalıştırır** `open` sunucuyu başlattığı andan itibaren ve T3 Code açık olsun ya da olmasın, bu sürenin tamamı için ödeme yaparsınız.
- **Ardından dosyalarıyla birlikte uyku moduna geçer.** Depoları ve T3 Code thread'leri 30 gün boyunca saklanır; Mac'ler ana makinelerini CI ile paylaştığı için çalışan süreçleri saklanmaz.
- **Devam ettirmek için `open --platform macos` çalıştırın.** Bu işlem yaklaşık bir iki dakika sürer ve T3 Code sunucusunu tekrar başlatır. T3 Code eşleşik kaldığı için uygulama yeni bir bağlantı olmadan yeniden bağlanır. O zamana kadar T3 Code, Tuist macOS'u çevrimdışı olarak gösterir: T3 Code'u açmak bir Mac'i uyandırmaz.

## Güvenlik {#security}

**Varsayılan olarak, kuruluşunuzun sandbox'larını kullanabilen her üye sizin sandbox'ınızda da komut çalıştırabilir**, ve dolayısıyla içindekileri okuyabilir: `open` komutunun sunucuya ilettiği Claude kimlik bilgileri, T3 Code ile giriş yaptığınız kimlik bilgileri, depolarınız ve sohbetleriniz. Ayrıca orada ne çalıştığını da değiştirebilirler. Bir sandbox'a kişisel kimlik bilgilerini koymadan önce, bir kuruluş yöneticisinden <.localized_link href="/guides/features/sandboxes#creator-only">Sandbox erişimini yalnızca oluşturucusuyla sınırla</.localized_link> ayarını açmasını isteyin veya kişisel hesabınızı kullanın. Bu ayarın olmadığı bir kuruluşta zaten kullandıysanız, kimlik bilgilerini paylaşılmış olarak kabul edin ve yenileriyle değiştirin.

`open` ve `ssh` yalnızca sizin oluşturduğunuz sandbox'ları kullanır ve başkası tarafından oluşturulmuş aynı ada sahip olanları reddeder. Hesap belirteci ile oluşturulan bir sandbox, o belirtece sahip olan herkes tarafından oluşturulmuş sayılır; bu nedenle belirteç paylaşmak yerine `tuist auth login` ile oturum açın. Sunucu başlatmadan önce `open`, sürümün sağlama toplamlarıyla doğrulanmış yepyeni bir T3 Code kopyası kurar.

Üzerinden [SSH](#ssh), yalnızca sandbox'a erişebilen üyeler bağlanır ve T3 Code'un bir URL'si yoktur.

`open` ile, her sandbox'ın T3 Code URL'si herkese açıktır çünkü T3 Code uygulaması Tuist'e giriş yapamaz ve diğer kaynaklardan gelen istekleri kabul eder çünkü T3 Code uygulaması kendi penceresinden bağlanır. Linux URL'sine sahip olan herkes, ücretini ödediğiniz sandbox'ı uyandırabilir, ancak T3 Code yalnızca tek kullanımlık bir bağlantıyla eşleştirilmiş istemcilere izin verir. Eşleştirme bağlantılarını gizli tutun ve artık kullanmadığınız eşleşmeleri T3 Code'un ayarlarından kaldırın. T3 Code, Tuist sandbox içinden bağlandığı için eşleştirilmiş her istemcinin adresini `127.0.0.1` olarak gösterir.

## Sandbox'u silme {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

Bu, T3 Code'un thread'leri ve içine klonladığınız her şey ile birlikte sandbox'ları ve `~/.ssh/config` dosyasındaki ana bilgisayarlarını siler.. `--platform` ve `--name`, `open` için yaptıkları gibi bunları seçer..
