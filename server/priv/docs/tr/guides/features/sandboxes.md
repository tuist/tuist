---
{
  "title": "Sandbox'lar",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Kodlama ajanları için Linux ve macOS sanal makineleri. Tuist Sandbox'ları boşta kaldığında duraklar ve dosyaları, derleme çıktıları ve araçları eksiksiz olarak kaldığı yerden devam eder."
}
---
# Sandbox'lar {#sandboxes}

Sandbox, bir kodlama ajanının komutlarını çalıştırdığı ve dosyalarını düzenlediği bir sanal makinedir. Her ajan oturumu, oturum boyunca checkout'u, derleme ürünlerini ve kurulu araçları koruyan kendi sandbox'ına sahip olur. Ajan boşta kaldığında sandbox duraklar; bir sonraki mesaj kaldığı yerden devam etmesini sağlar.

Sandbox'lar, <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ile aynı filoda, ekibinizin <.localized_link href="/guides/features/cache">önbelleğinin</.localized_link> yanında çalışır; böylece bir ajanın derlemeleri, CI ve yerel makinelerinizle aynı önbelleğe alınmış derleme çıktılarını kullanabilir.

Linux ve macOS sandbox'ları tüm Tuist hesapları için kullanılabilir. Şuradan kullanabilirsiniz:

- **<.localized_link href="/guides/features/sandboxes/amp">Amp</.localized_link>**: Amp çalışma alanınızın orblarını Tuist üzerinde çalıştırın veya <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac eklentisi</.localized_link> ile herhangi bir Amp thread'ine Xcode derlemeleri için bir Mac atayın.
- **<.localized_link href="/guides/features/sandboxes/claude">Claude</.localized_link>**: Claude Managed Agents oturumlarını ve Claude Code bulut oturumlarını (claude.ai, masaüstü ve mobil uygulamalar ve `claude --cloud`) Tuist üzerinde çalıştırın.
- **<.localized_link href="/guides/features/sandboxes/devin">Devin</.localized_link>**: Devin'i bir kez bağlayın ve oturumları Devin Outposts aracılığıyla Tuist üzerinde çalışsın, böylece Devin uygulamalarınızı bir Mac üzerinde derler ve test eder.
- **<.localized_link href="/guides/features/sandboxes/gemini">Gemini</.localized_link>**: Google'ın Gemini Managed Agents kendi altyapınızda barındırılan ortamlarını Tuist üzerinde, Linux veya macOS'ta çalıştırın.
- **<.localized_link href="/guides/features/sandboxes/pi-roam">Pi Roam</.localized_link>**: Bir Mac veya Linux sandbox'ını makine olarak ekleyin ve herhangi bir oturumdan üzerinde çalışın.
- **[Tuist CLI](#cli)**: terminalinizden veya API aracılığıyla kendi araçlarınızdan sandbox'lar oluşturun ve bunlarda komutlar çalıştırın.
- **[SSH](#ssh)**: `ssh tuist.run` komutu, Tuist profilinizdeki SSH anahtarlarıyla sandbox'larınıza erişmenizi sağlar; CLI gerekmez.

## CLI ile başlayın {#cli}

Terminalinizden `tuist sandbox` ile bir sandbox oluşturun ve içinde komutlar çalıştırın.

### 1. Oturum açın {#cli-log-in}

Hesabın herhangi bir üyesi sandbox'larını oluşturabilir ve yönetebilir:

```bash
tuist auth login
```

### 2. Sandbox oluşturma {#cli-create}

```bash
tuist sandbox create --account <account-handle>
```

`<account-handle>` değerini, sandbox'ın sahibi olacak hesabın handle'ı ile değiştirin. Tam handle'ı yapılandırılmış bir Tuist projesinden çalıştırırken `--account` değerini atlayabilirsiniz; bu durumda CLI, o handle'daki hesabı kullanır.

Bu bir Linux sandbox'ı oluşturur. Mac için `--platform macos` parametresini kullanın. `--xcode` parametresini bir sürümle, örneğin `--xcode 26.1.1`, birlikte kullanarak o sürüme sahip bir Mac için [Xcode](#xcode); bu, `--platform macos` anlamına gelir. Daha büyük bir yapılandırma için `--vcpus` seçeneğini `--memory-gb` ile birlikte iletin [konfigürasyon](#platforms), `--guaranteed-vcpus` ile bir Linux sandbox'ına daha fazla [CPU](#guaranteed-cpu) ve daha büyük bir disk için `--workspace-gb` parametresini ekleyin. Sandbox, oluşturulduktan sonra iki saat çalışır ve her devam ettirmede süre sıfırlanır; 5 dakika ile bir gün arasında bir süre için `--lifetime-minutes` parametresini kullanın. Ömrü dolduğunda, çalışan komutları iptal edilir, duraklatılır ve dosyaları saklanarak arşivlenir; böylece unutulmuş bir sandbox hesabınızın kapasitesini kullanmayı bırakır. Komut, sandbox çalışmaya başladıktan sonra döner ve ID'si dahil olmak üzere ayrıntılarını yazdırır. Her ana bilgisayar meşgul olduğunda, örneğin CI işleri paylaşımlı Mac'leri tutarken, sunucu oluşturmanın `fleet_busy` hatasıyla başarısız olmasından önce 25 saniye bekler; 5 dakikaya (en fazla bir saate) kadar denemeye devam etmek için `--wait-timeout 5m` parametresini kullanın, bu sırada neden stderr'a yaklaşık dakikada bir tekrarlanır.

### 3. Komutları çalıştırma {#cli-exec}

```bash
tuist sandbox exec --account <account-handle> <sandbox-id> -- uname -s
```

Komut, sandbox içinde `bash -l` ile çalışır ve eğer duraklatıldıysa önce o devam ettirilir. `tuist`, ne kadar sürerse sürsün çıktısını akış olarak verir ve komutun durumuyla çıkar; Ctrl-C onu sandbox içinde iptal eder. `--cwd`, Gerektiğinde `--env NAME=VALUE` ve `--timeout` (altı saate kadar) kullanın. `--timeout` olmadan, bir komut bir saat sonra durur; sandbox'ı `tuist sandbox extend` ile uzatmak, bu son tarihi sandbox'ın yeni sona erme zamanına taşır, böylece başlattığınız sunucu sandbox çalıştığı sürece çalışmaya devam eder. Zaman aşımı veya sandbox ömrünün sonu nedeniyle durdurulan bir komut, çıktısının sonunda bu durumu belirtir.

Komut `tuist`'tan bağımsız olarak çalışır, böylece bağlantı kopsa bile hayatta kalır. Uzun bir derlemeyi, bir ajanınki gibi zaman sınırı olan bir araç çağrısına sığdırmak için `--wait <seconds>` parametresini iletin: süre ilk geçtiğinde, `tuist` komutu çalışır durumda bırakır, 75 ile çıkar ve çıktısının kaldığı yerden devam eden ve komutun durumuyla çıkan `tuist sandbox exec <sandbox-id> --attach <command-id> --stdout-offset … --stderr-offset …` komutunu yazdırır.

### Checkout'unuzda bir komut çalıştırın {#cli-run-checkout}

`tuist exec`, çalıştırma için oluşturduğu bir sandbox'ta, yerel checkout'unuza karşı tek bir komut çalıştırır; böylece bir test paketi veya derleme, sandbox'u sizin yönetmenize gerek kalmadan başka bir yerde çalışır:

```bash
tuist exec -- npm test
```

Argümanlar, tırnak işaretleri de dahil olmak üzere, tam olarak yazdığınız gibi iletilir. Birden fazla komut veya bir boru hattı çalıştırmak için, bunları tek bir tırnak içine alınmış argüman olarak iletin, örneğin `tuist exec -- 'npm ci && npm test'`.

Bir Linux sandbox oluşturur (Mac için `--platform macos` veya şuradan önyükleme yapmak için `--snapshot` [snapshot](#snapshots)), Git çalışma ağacınızı `tuist sandbox sync` yaptığı gibi içine yansıtır; commit edilmemiş ve izlenmeyen dosyalar dahil olmak üzere, komutu çalıştırdığınız dizinle eşleşen dizinde komutu çalıştırır. Çıktı geri akar ve `tuist` komutun çıkış durumuyla sonlanır. Sandbox daha sonra silinir; bu, komut başarısız olduğunda veya Ctrl-C tuşlarına bastığınızda da geçerlidir. `--copy-back <path>`, komutun yazdığı bir dosyayı veya dizini (örneğin bir test raporunu), başarısızlık durumunda bile checkout'unuzdaki aynı yola geri getirir.

Tek bir sandbox içinde tekrarlanan çalıştırmalar daha hızlıdır: ilk çalıştırmanın oluşturduğu sandbox'ı korumak için `--keep` seçeneğini, sonraki çalıştırmalar için ise `--sandbox <id or name>` seçeneğini kullanın. Her biri yalnızca değişen dosyaları gönderir ve önceki çalıştırmalardan kalan derleme çıktıları korunur, böylece artımlı derlemeler ve test çalıştırıcıları kaldıkları yerden devam eder. `tuist exec`, `--sandbox` ile belirttiğiniz bir sandbox'ı asla silmez.

### Yaygın görevler {#cli-tasks}

Bu örnekler, yapılandırılmış bir Tuist projesinde olduğunuzu varsayar. Aksi takdirde, her komuta `--account <account-handle>` ekleyin.

| Görev | Komut |
| --- | --- |
| Sandbox'ları listele | `tuist sandbox list` |
| Birini göster | `tuist sandbox show <id>` |
| Duraklat veya devam ettir | `tuist sandbox pause <id>`, `tuist sandbox resume <id>` |
| Süresi dolsa bile çalışır durumda tut | `tuist sandbox extend <id> --lifetime-minutes 240` |
| Yerel Git çalışma ağacının dosyalarını içine yansıt | `tuist sandbox sync <id>` |
| Çalıştırma için oluşturulan bir sandbox'ta checkout'unuzda bir komut çalıştırın | `tuist exec -- <command>` |
| Başlatılmış iOS Simülatörünün veya bir macOS sandbox'ının tam ekran görüntüsünü al | `tuist sandbox screenshot <id> --out shot.png`, `tuist sandbox screenshot <id> --screen --out screen.png` |
| Dosyaları içeri veya dışarı kopyala | `tuist sandbox cp <id>:<path> <local-path>`, `tuist sandbox cp <local-path> <id>:<path>` |
| Sil | `tuist sandbox delete <id> --yes` |
| Kullanımı gör | `tuist sandbox analytics` |
| Bu fatura döneminin maliyetini, kredilerini ve faturalandırılan tutarı görüntüleyin | `tuist sandbox usage` veya `GET /api/accounts/{handle}/sandboxes/usage` |

Makine tarafından okunabilir çıktı için `--json` ekleyin. Tüm seçenekler için <.localized_link href="/cli/sandbox">CLI referansına</.localized_link> bakın. Bunun yerine sandbox'ları koddan yönetmek için aynı işlemleri [Tuist API](https://tuist.dev/api/docs) `/api/accounts/{account_handle}/sandboxes` altında veya bir ajanın bunları <.localized_link href="/guides/features/agentic-coding/mcp">MCP</.localized_link> üzerinden kullanmasına izin verin.

Etkileşimli olarak oturum açamayan araçlar, örneğin bir macOS sandbox'ında derleme yapan bir ajan eklentisi, bunun yerine `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteciyle</.localized_link> kimlik doğrulaması yapabilir. Hesabın bir üyesinin yapabileceği her şeyi yapabilir: sandbox'lar oluşturabilir, bunlarda komutlar çalıştırabilir ve bunları duraklatabilir, devam ettirebilir, arşivleyebilir ve silebilir. Entegrasyon ayarları ve bir entegrasyona hizmet eden sandbox'larda komut çalıştırmak hesap yöneticilerinde kalır.

### Tarayıcınızda bir HTTP uygulaması açın {#https-ports}

HTTPS sandbox URL'leri yapılandırılmış sunucularda, bir macOS veya Linux sandbox'ında bir HTTP portunu dışa açın:

```bash
tuist sandbox expose <sandbox-id> 3200
```

Komut kararlı bir HTTPS URL'si yazdırır ve sonlanır. Tarayıcınızda açın ve Tuist'te oturum açın. Bu sandbox'ta komut çalıştırmak için her kullanıcının izne ihtiyacı vardır; URL'yi kopyalamak erişim izni vermez. HTTP akışı ve WebSockets aynı URL üzerinden çalışır.

Uygulamayı bağımsız olarak başlatın ve çalışır durumda tutun. Bir bağlantı noktasını açmak uygulamayı başlatmaz, duraklatılmış bir sandbox'ı uyandırmaz (bir [kalıcı sandbox](#persistent) `wake=true` ile açılan bağlantı noktası hariç) veya ömrünü uzatmaz: süre dolduğunda sandbox duraklar, uygulama durur ve URL bu durumun ne zaman gerçekleştiğini ve nasıl devam ettirileceğini gösterir. `tuist sandbox expose`, sandbox'ın ne zaman sona ereceğini yazdırır; çalışır durumda tutmak için `tuist sandbox extend` veya bir yönlendirme etkin olduğu sürece uzatmak için `tuist sandbox port-forward --keep-alive` komutunu çalıştırın. Örneğin, kurulu `serve-sim` uygulamanızı `tuist sandbox exec` ile ön planda başlatın; komut çalışırken CLI'nin geri dönmesini istiyorsanız `--wait` kullanın. serve-sim'in kendi uzak erişim kimlik doğrulamasını etkin tutun: `--auth-token` kullanan sürümler, HTTPS URL'sinde eşleşen `#token=…` parçasını gerektirir. Tuist, bu parçayı oturum açma işlemi boyunca korur ve uygulamanın kimlik doğrulama üst bilgilerini ile çerezlerini iletir; serve-sim'in kimlik doğrulamasının yerine geçmez. Uygulama gizli anahtarlarını URL sorgu dizesine eklemeyin.

```bash
tuist sandbox ports <sandbox-id>
tuist sandbox unexpose <sandbox-id> 3200
```

Bir URL'yi iptal etmek uygulamayı çalışır durumda bırakır, yeni istekleri reddeder ve mevcut akışları 45 saniye içinde kapatır. O portu tekrar açığa çıkarmak farklı bir URL üretir. URL'ler duraklatma/devam ettirme durumundan sağ çıkar, ancak yalnızca çalışan, süresi dolmamış sandbox'lara erişilebilir. Tarayıcı yetkilendirmesi en fazla bir saat sürer; tekrar giriş yapmak için yeniden yükleyin. URL'yi açmak için kullanılan Tuist oturumundan çıkış yapmak, sandbox erişimini kaybetmek veya kuruluşunuzun SSO/MFA gereksinimlerindeki değişiklikler de yetkilendirmesini geçersiz kılar. Ağ geçidi yeniden başlatmalarından sonra akışların yeniden bağlanması gerekir; bu, devam ettirilebilir CLI TCP yönlendirmesinden ayrıdır.

Programlar, oturum açmak yerine port erişimi için oluşturulan belirteci kullanarak URL'ye ulaşır. `tuist sandbox ports --json` komutu ve API bunu `access_token` olarak, belirteci `tuist_port_token` sorgu parametresi olarak içeren `access_url` ile birlikte döndürür. Belirteci `X-Tuist-Port-Token` üstbilgisi olarak gönderin veya `access_url` adresini açın; bu adresi açan bir tarayıcı, belirteci bir saat boyunca bir çerezde saklar. Tuist, istek uygulamanıza ulaşmadan önce belirteci kaldırır. Her belirteç, portu listeleyen veya erişime açan kişiye aittir ve yalnızca sandbox'a erişimleri olduğu sürece geçerlidir: kuruluştan ayrılmak, yalnızca oluşturucuya özel erişim veya daha kısıtlı bir misafir izni verilmesi belirteci anında sonlandırır. Bir OAuth uygulaması, bir ajan kaydı, bir Amp çalışma alanı bağlantısı, bir Claude Code ortamı veya bir iş yükü güven politikası aracılığıyla alınan bir belirteç de bunlar iptal edildiğinde veya bağlantısı kesildiğinde sona erer; OAuth uygulaması için bu süre 30 saniyedir. Belirtece veya `access_url` adresine sahip olan herkes porta erişebilir, bu nedenle bunları gizli bilgi olarak ele alın. Tüm belirteçleri iptal etmek için portu `rotate_token=true` ile yeniden erişime açın; portun erişimini kapatmak da belirteçleri iptal eder.

Bir uygulamayı URL'ye sahip olan herkesle, oturum açmadan veya belirteç kullanmadan paylaşmak için `visibility=public` ile dışa açın. Tekrar özel yapmak için `visibility=members` ile tekrar dışa açın. Genel URL'lere internetteki herkes erişebilir, bu nedenle bir uygulamayı yalnızca kendi kimlik doğrulaması olduğunda veya özel bir şey barındırmadığında genel yapın.

Tuist, başka bir web sitesindeki bir betik veya bir masaüstü uygulamasının penceresi gibi farklı kaynaklardan gelen sandbox URL isteklerini reddeder. İstemcileri farklı bir kaynakta bulunan bir public URL için `cross_origin=true` ile erişime açın. (`PUT .../ports/{port}?visibility=public&cross_origin=true` veya `expose_sandbox_port` içinde `cross_origin: true` ile. Bu istekler daha sonra uygulamanıza herhangi bir Tuist oturum açma işlemi veya token olmadan ulaşır ve uygulamanızın kendi CORS üstbilgileri diğer kaynağın neleri okuyabileceğine karar verir. Members URL'leri bunları asla kabul etmez.

Yapılandırılmış sonuçlar için `--json` kullanın. API, `PUT` (isteğe bağlı `visibility` ve `rotate_token` sorgu parametreleriyle birlikte), `DELETE /api/accounts/{account_handle}/sandboxes/{sandbox_id}/ports/{port}` ve `GET .../ports` sağlar. MCP, `expose_sandbox_port` sağlar, `list_sandbox_ports` ve `unexpose_sandbox_port`. Bu URL'ler Amp'in portallarının yerini almaz ve bir iframe'e gömülemez. Service worker'lar desteklenmez.

### Sandbox içinde Tuist {#tuist-in-sandbox}

macOS sandbox'ları Tuist CLI ile birlikte gelir. Projeniz Tuist'i mise aracılığıyla sabitlediğinde (`mise.toml` veya `.tool-versions`), `tuist` bunun yerine o sürümü çalıştırır ve bir komutun ona ihtiyacı olduğunda ilk kez kurulur. `tuist sandbox exec` ile başlattığınız her komut, mise'ın shim'lerini (`$HOME/.local/share/mise/shims`) `PATH`'te en başa ve görüntünün Tuist'ini en sona koyar, böylece `tuist` ve diğer mise araçlarınız komutlarınızda ve bir şemanın post-actions'ı gibi Xcode derleme aşamalarında çalışır. Her Mac ayrıca `/opt/tuist/agent-guide.md` konumunda, görüntüsünden oluşturulmuş bir kodlama ajanları kılavuzu taşır: Xcode'u ve simülatörleri, deposunun nerede olduğu ve hazır bir anlık görüntünün neler içerdiği. Mac üzerinde çalışan Claude Code, Codex ve Amp bunu kendi talimat dosyalarından bulur.

`tuist sandbox exec` ile başlattığınız her komut ayrıca bir Tuist runner'ın aldığını da alır, böylece sandbox'taki derlemeler kimlik bilgilerini geçmenize gerek kalmadan hesabınızın <.localized_link href="/guides/features/cache">önbelleğini</.localized_link> kullanır:

- `TUIST_URL` ve sandbox'ın ana bilgisayarı ona ulaşabildiğinde, örneğin macOS'ta, aynı raftaki önbelleğin `TUIST_CACHE_ENDPOINT`'i.
- `TUIST_OIDC_TOKEN`, o komut için kısa ömürlü bir kimlik belirtecidir. Tuist CLI 4.218.0 ve sonrası bununla kendi kendine oturum açar; 4.215.0 ile 4.217.x sürümlerinde, önce aynı komutta `tuist auth login` çalıştırın.

Belirteç her komut için basılır ve yalnızca o komut çalışırken bir Tuist belirteciyle değiştirilebilir, bu nedenle bir sandbox asla uzun ömürlü bir kimlik bilgisi tutmaz. Komutu başlatan kişinin veya belirtecin önbellekle yapabileceğinden fazlasını asla vermez: yalnızca belirteçlerin yazabildiği bir önbelleğe sahip bir hesabın üyeleri okuma erişimi alır ve bir hesap belirteci, sandbox'ın önbelleği kullanabilmesi için `account:sandboxes:write` ile birlikte `ci` gibi önbellek kapsamlarına ihtiyaç duyar. `--env` ile ilettiğiniz değişkenler önceliklidir.

## SSH ile bağlanma {#ssh}

Düz `ssh` ve Tuist profilinizdeki SSH anahtarlarıyla sandbox'larınıza erişin. Tuist CLI'ına ihtiyacınız yok.

```bash
ssh tuist@tuist.run
```

İlk seferinde, kabul etmeden önce ssh'nin ana bilgisayar anahtarı parmak izini `SHA256:6VIg9iEeqjM+pdowZfik8EWTGog+OE4N5V8KL7m6DBQ` olarak gösterdiğini kontrol edin. Anahtarınız henüz profilinizde değilse, terminal bir bağlantı ve bir kod yazdırır. Bağlantıyı açın, Tuist'te oturum açın, sayfanın aynı kodu gösterdiğini kontrol edin ve onaylayın. Sayfa daha sonra bir onay kodu gösterir: bunu terminale yazın ve aynı SSH oturumu devam eder. Yalnızca kendi terminalinizin yazdırdığı bir bağlantıyı açın ve onay kodunu asla paylaşmayın. Anahtarları şuraya da ekleyebilirsiniz: **Kişisel ayarlar > SSH anahtarları**, ve bunları oradan veya `ssh-key rm` ile kaldırın. Güvenlik anahtarları (`sk-` anahtarları) desteklenmez.

Sandbox yönetim istemini açmak için `ssh tuist@tuist.run` komutunu kullanın. `ssh tuist.run` komutu yerel kullanıcı adınızı gönderir; bu da hala bağlı bir kişisel hesabınız varsa bir sandbox seçebilir. İstemde, kuruluş tanıtıcınızı ve sandbox adınızı bulmak için `ls` komutunu çalıştırın:

| Komut | Ne işe yarar |
| --- | --- |
| `ls` | Üyesi olduğunuz her hesaptaki sandbox'larınızı listeler |
| `new --account my-org` | `my-org` içinde bir Linux sandbox'ı oluşturun |
| `ssh my-org+my-app` | `my-org` içindeki `my-app`'te bir shell açın |
| `whoami` | Anahtarınızın sizi kim olarak oturum açtırdığını gösterir |
| `ssh-key ls`, `ssh-key rm <fingerprint or name>` | Profilinizdeki SSH anahtarlarını listeler veya kaldırır |
| `help` | Komutları listeler |

Ayrıca terminalinizden sandbox'ları listeleyebilir veya oluşturabilirsiniz, örneğin `ssh tuist@tuist.run ls --json` veya `ssh tuist@tuist.run new --account my-org --macos`.

Oluşturulan `brisk-otter` gibi bir ad yerine bir ad seçmek için `--name my-app` kullanın. Bu kuruluşta bir projeye bağlı bir depo için `--repository <owner/name>` ekleyin. Linux, deponun `[sandbox.linux]` prebuild'inden başlar ve checkout `/workspace/amp/repo` dizinindedir. `--macos` ile bir [hazır Mac](#ready-macs) checkout `~/work/<name>` dizininde olacak şekilde.

Doğrudan bağlanmak için kuruluş tanıtıcısını `+` işaretinden önce, sandbox adını, kimliğini veya benzersiz kimlik önekini (en az dört karakter) sonrasına yerleştirin. Bağlı bir kişisel hesap olmadan, yalın adlar bir sandbox seçmek yerine yönetim istemini açar. Betiklerde, `ls` ile yalın bir hedef, dosyalar yerine sandbox'ları listeler.

```bash
# Open a shell, resuming the sandbox if paused
ssh my-org+my-app@tuist.run

# Run one command and return its exit status
ssh my-org+my-app@tuist.run make test
```

Linux'ta `/workspace` içinde `user` olarak oturum açarsınız; macOS'ta ise sandbox komutlarının çalıştığı kullanıcı olarak oturum açarsınız. Bağlıyken bir sandbox uyanık kalır. Erişim, CLI ile aynı kuralları izler: sandbox içinde komut çalıştırmak için izne ihtiyacınız vardır ve anahtarınızı kaldırmak, organizasyondan ayrılmak veya organizasyonunuzun SSO ya da iki faktörlü doğrulama gereksinimlerinde bir değişiklik yapmak, açık oturumları iki dakika içinde kapatır. `scp` ve `sftp` henüz desteklenmiyor.

Bir geliştirme sunucusunun bağlantı noktası gibi bir sandbox bağlantı noktasını bilgisayarınızda açmak için onu `-L` ile yönlendirin:

```bash
ssh -L 3000:localhost:3000 my-org+my-app@tuist.run
```

Ardından `http://localhost:3000` adresini açın. Yalnızca sandbox'ın kendi portları yönlendirilebilir. Linux'ta, yönlendirilen bir bağlantı bir saat sonra sona erer ve istemciniz başka bir bağlantı açar.

Mac'te kendi SSH anahtarınızla özel depoları klonlamak için `ssh -A` ile bağlanın. Sandbox daha sonra siz bağlıyken anahtarınız dizüstü bilgisayarınızdan ayrılmadan dizüstü bilgisayarınızın SSH agent'ını kullanır, böylece `git clone git@github.com:owner/repo.git` çalışır. O sandbox'ta komut çalıştırabilen herkes, siz bağlıyken agent'ınızı da kullanabilir, bu nedenle onu yalnızca güvendiğiniz sandbox'lara yönlendirin. Linux sandbox'ları henüz agent yönlendirmeyi desteklemiyor. Bir dosyayı kopyalamak için onu bir komuta pipe edin, örneğin `ssh my-org+my-app@tuist.run 'cat > notes.txt' < notes.txt`.

OpenSSH 10 veya sonraki bir sürümle, `ssh <name>.tuist.run` ile de bağlanabilirsiniz. SSH sunucuya hangi ana bilgisayar adını yazdığınızı söylemez, bu nedenle bir `User` ayarlayan herhangi bir `Host *` bloğunun üzerine, onu kullanıcı adı olarak gönderen bir kural ekleyin:

```bash
tuist sandbox ssh-config >> ~/.ssh/config
ssh my-app.tuist.run
```

Kural, daha sonra oluşturacağınızlar dahil tüm sandbox'ları kapsar. Sürümünüzü `ssh -V` ile kontrol edin.

Birden fazla SSH anahtarınız varsa, ssh bunları sırayla sunar ve Tuist profilinizdeki ilk anahtarla oturum açmanızı sağlar. Birini seçmek için `~/.ssh/config` dosyasına ekleyin:

```text
Host tuist.run *.tuist.run
  IdentitiesOnly yes
  IdentityFile ~/.ssh/id_ed25519
```

## Kodlama ajanları için Mac sidecar {#coding-agents}

Linux üzerinde çalışan bir kodlama ajanı, örneğin bir bulut ajan oturumu, çalıştığı yerde dosyaları düzenlemeye devam ederken macOS sandbox'ında Apple platformu kodunu derleyebilir, test edebilir ve çalıştırabilir. Buna *Mac sidecar*:  denir, ajan kendi işini kontrol etmek için yalnızca bir Mac'e bağlanır. Amp'te <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac eklentisini</.localized_link> kurun. Claude Code veya Cursor gibi diğer ajanlar için:

1. Ajanı Tuist <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusuna</.localized_link> bağlayın. `create_sandbox` aracı, ajana Mac'i nasıl yöneteceğini söyler.
2. Tuist CLI'yi ajanın çalıştığı yere kurun, örneğin ortamın kurulum betiğinde: `mise use -g tuist@latest` veya `curl -fsSL https://github.com/tuist/tuist/releases/download/<version>/tuist-linux-x86_64.tar.gz | tar -xz -C /usr/local/bin tuist` (ARM üzerinde `tuist-linux-aarch64`).
3. CLI'nin kimlik doğrulamasını yapın. MCP sunucusunun oturum açma işlemi buna aktarılmaz, bu nedenle ya bir hesap üyesi olarak `tuist auth login` çalıştırın ya da `TUIST_TOKEN`'ı `account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirtecine</.localized_link> ayarlayın.
4. Ortam ağ erişimini kısıtlıyorsa, `tuist.dev` alan adına izin verin. CLI dosyaları Mac'e bu adres üzerinden yükler, bu nedenle başka bir alan adına gerek duymaz.
5. İsteğe bağlı olarak, aracıya her seferinde sormadan Mac'leri oluşturup silme izni verebilirsiniz. Aracılar, bir Mac hesabınızın limitlerinden düşeceği için `create_sandbox` çağırmadan önce ve bu işlem geri alınamayacağı için `delete_sandbox` çağırmadan önce izin ister. Claude Code'da, MCP sunucusunu kaydettiğiniz adı (`tuist` gibi) kullanarak `.claude/settings.json` dosyasında her ikisine de izin verin:

   ```json
   {
     "permissions": {
       "allow": ["mcp__tuist__create_sandbox", "mcp__tuist__delete_sandbox"]
     }
   }
   ```

Kurulumu aracıya yaptırmak için ona şu istemi verin:

```text
Set up this environment so you can build and test this project on a Tuist macOS sandbox.

Read https://tuist.dev/en/docs/guides/features/sandboxes#coding-agents and follow its "Mac sidecar for coding agents" section. It's the current Tuist guide for this, so prefer it over anything you remember about Tuist.

You're done when you have created a Mac with create_sandbox, synced this repository to it with tuist sandbox sync, run the project's build there with tuist sandbox exec, and deleted the Mac.

Ask me before anything that needs my login or approval, such as tuist auth login. If a step fails or is blocked, stop and tell me which step you reached and the exact error, without secrets.
```

Aracı, görev başına bir Mac oluşturur ve [Xcode](#xcode) proje sabitlemelerini kullanır: `create_sandbox` seçebileceği Xcode sürümlerini listeler ve aracıya projenin sabitlemesini, örneğin `.xcode-version` dosyasını okumasını söyler. Her komuttan önce `tuist sandbox sync` çalıştırır. Git'in yok saymadığı dosyaları, commit'lenmiş olsun ya da olmasın kopyalar ve sonrasında yalnızca değişenleri kopyalar. Mac zaten şunlara sahiptir: [Tuist](#tuist-in-sandbox), varsa projenin sabitlenmiş sürümüne sahip olur, hesabınızın önbelleğinde oturum açmıştır ve aracı Mac'in kılavuzunu bir kez okur. Aracı ardından `xcodebuild` gibi komutları `tuist sandbox exec` ile çalıştırır, uygulamayı Simulator'da başlatır ve MCP sunucusunun `get_sandbox_screenshot` veya `tuist sandbox screenshot` komutuyla size gösterir, derlenmiş bir uygulama gibi sonuçları `tuist sandbox cp` ile geri kopyalar ve görev tamamlandığında Mac'i siler. Bir Mac, son komutundan sonra 10 dakika boyunca çalışır durumda kalır, böylece bir sonraki hemen başlar; `tuist sandbox pause` onu daha erken geri kazandırır. Arkada bırakılan bir Mac ardından duraklatılır, iki saatlik ömrü dolduğunda arşivlenir ve 14 gün sonra silinir; aracı uzun bir derlemeden önce ömrü uzatır.

Yalnızca MCP sunucusuna sahip olan ve Tuist CLI'ı bulunmayan bir aracı, yine de Mac üzerinde `start_sandbox_command` ile komutlar çalıştırabilir ve bunları `read_sandbox_command` ile takip edebilir. Yalnızca Mac'in zaten sahip olduklarını derler, çünkü MCP araçları aracıların yerel dosyalarına erişemez: hesabınız o depo için Mac'leri hazırladığında ve Mac `repository` ile oluşturulduğunda deponun varsayılan dalını, aksi takdirde hiçbir şeyi kullanmaz, bu nedenle aracı ihtiyacı olanı klonlar.

## Bir depo için Mac'leri hazır hale getirme {#ready-macs}

Bir depo için oluşturulan bir Mac, derlemeye hazır olarak başlatılabilir: varsayılan dal `~/work/<name>` dizinine klonlanır, ön derleme betiğiniz orada çalıştırılır ve derleme ürünleri yerleştirilir. Depo ile birlikte bir Mac isteyen herhangi bir aracı, MCP sunucusunun `repository` parametresiyle `create_sandbox` komutunu, Amp için <.localized_link href="/guides/features/sandboxes/amp#remote-mac">Tuist Mac eklentisini</.localized_link> veya `tuist sandbox create --repository owner/name` komutunu kullanıyor olsun, bir Mac alır..

1. Tuist'e depoya erişim izni verin:
   - **GitHub**: depoyu Tuist projelerinizden birine bağlayın (Proje ayarları → Entegrasyonlar). Tuist, GitHub App kurulumunuzla depoyu okur ve klonlar.
   - **GitLab** (GitLab.com veya kendi yönettiğiniz): hesabınızın <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci">GitLab CI bağlantısına</.localized_link> bir API erişim belirteci ekleyin (Ayarlar → Entegrasyonlar). GitLab'da bunu, aşağıdaki **Reporter** rolüne ve `read_api` ile `read_repository` kapsamlarına sahip olarak oluşturun. Tuist `tuist.toml` dosyasını okur ve oluşturucu Mac'leri bu belirteçle varsayılan dalı klonlar. Bakınız: [GitLab depoları](#gitlab-repositories).
2. Betikleri commit'leyin ve deponun varsayılan dalının kök dizinindeki <.localized_link href="/references/tuist-toml#sandbox">`tuist.toml`</.localized_link> dosyasında adlandırın:

   ```toml
   [sandbox.macos]
   prebuild = "scripts/sandbox-prebuild"
   boot = "scripts/sandbox-boot"
   ```

   Her iki yol da depo kök dizinine görelidir ve çalıştırılabilir olmalıdır. Herhangi biri boş bırakılabilir.
3. İsteğe bağlı olarak, deponun Mac'lerinin başlatacağı [Xcode ve macOS](#repository-toolchain) sürümlerini sabitleyin.

**`prebuild`** Mac'leri hazırlar. Tuist bunu, varsayılan dalın klonunda, `TUIST_SANDBOX_SNAPSHOT=1` ayarlanmış olarak, hesabınızın <.localized_link href="/guides/features/cache">önbelleğinde</.localized_link> oturum açmış boşta bir derleyici Mac üzerinde en fazla bir saat boyunca çalıştırır ve ardından Mac'in disklerini kaydeder. Araçları ve bağımlılıkları kurun, projeyi oluşturun ve burada derleyin:

```bash
#!/usr/bin/env bash
set -euo pipefail
mise install
tuist install
tuist generate --no-open
xcodebuild build -workspace App.xcworkspace -scheme App \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

İmajın en yeni Pro iPhone'u için derleyin (Xcode 27.2'de iPhone 18 Pro): hazırlanan her Mac, çalıştığı anda onu başlatmaya başlar. Ön derlemeye gizli anahtarlar koymayın: betiğin diskte bıraktıklarını saklar.

**`boot`** depo için oluşturulan her Mac'te, klon üzerinden, Mac'i kullanan kişi veya aracı olarak, ilk komutundan önce ve yalnızca soğuk bir başlatmadan sonra (duraklatılmış bir Mac belleğini korur) tekrar çalışır. Hizmetleri başlatın ve kullanıcının kendi kimlik bilgilerini gerektiren işlemlere burada giriş yapın. En fazla iki dakika çalışır ve çıktısı ilk komutun çıktısından önce görünür.

`prebuild` betiğinin geride bıraktığı anlık görüntü, deponun **prebuild**. Bir depo için veya henüz bir prebuild'i olmayan bir Xcode için oluşturulan ilk Mac, yalın olarak başlar: varsayılan dalı klonlar ve sonraki Mac'ler için bir derleyici Mac prebuild çalıştırırken kendisi de `prebuild` betiğini çalıştırır. `tuist sandbox sync` dahil olmak üzere komutları bunu bekler ve betiğin çıktısını gösterir.

Hazırlanmış bir Mac'e yapılan ilk `tuist sandbox sync` yalnızca prebuild commit'inden farklı olan dosyaları gönderir, böylece Xcode yalnızca bunların değiştirdiğini yeniden derler. Tuist, bir prebuild eksik olduğunda (yeni bir `prebuild` yolu, yeni bir Xcode veya yeni bir imaj) ve depo için Mac'ler oluşturulurken, varsayılan dala yapılan bir commit `prebuild` betiğini değiştirdiğinde kendi kendine bir prebuild çalıştırır. Yalnızca varsayılan dal değiştiği için çalıştırmaz: Mac'leri varsayılan dala yakın tutmak için <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">CI'dan prebuild'leri çalıştırın</.localized_link> veya <.localized_link href="/guides/features/sandboxes#prebuild-schedule">bir zamanlama ayarlayın</.localized_link>. **Sandboxlar → Ön Derlemeler** her deponun prebuild betiğini, en son prebuild'inin commit'ini ve her prebuild'i çıktısı, süresi ve Mac'lerin hazır hale gelmesinin ne kadar sürdüğü bilgileriyle listeler.

Her prebuild, tipik olarak 5 ila 10 dakika boyunca bir derleyici Mac üzerinde çalışır ve depo için oluşturulan bir Mac gibi sıradan macOS sandbox dakikaları olarak faturalandırılır.

### GitLab depoları {#gitlab-repositories}

Bir GitLab projesini ana bilgisayarı ve yoluyla, örneğin `gitlab.com/group/subgroup/app` veya `gitlab.example.com/ios/app` şeklinde veya klonlama URL'si ile adlandırın. Ana bilgisayar, hesabınızın GitLab CI bağlantısının ana bilgisayarı olmalıdır. Tuist, projeyi okumak için bağlantının API erişim belirtecine ihtiyaç duyar; GitLab runner'ın kendisi işe dahil değildir.

Bazı şeyler GitHub'dan farklıdır:

- **Belirteç yalnızca oluşturucu Mac'lere ulaşır.** Okuyabildiği her proje için uzun ömürlü bir kimlik bilgisi olduğundan, Tuist bunu yalnızca hesap yöneticilerinin erişebildiği ve ön derlemeleri çalıştıran oluşturucu Mac'lere verir; asla insanlar veya aracılar için oluşturulan Mac'lere vermez. Hazırladığınız projelerle sınırlı bir proje veya grup erişim belirteci, bu açığı küçük tutar.
- **Ön derlemesi olmayan bir Mac, klon olmadan başlar.** `tuist sandbox sync` checkout'u gönderdikten sonra yine de `boot` komutunu çalıştırır, ancak `prebuild` komutunu kendisi çalıştırmaz. Önce bir ön derleme çalıştırın, örneğin CI'dan.
- **Bir ön derleme zamanlaması yoktur.** GitLab projeleri Tuist projelerine bağlanmaz, bu nedenle ön derlemeleri [CI'dan](#prebuilds-from-ci), örneğin zamanlanmış bir pipeline'dan çalıştırın. `prebuild` betiği değiştiğinde Tuist yine de bir tane çalıştırır.

### CI'dan prebuild'leri çalıştırma {#prebuilds-from-ci}

Bir prebuild'i CI'ınızdan size uygun olduğunda çalıştırın: varsayılan dala yapılan birleştirmelerden sonra, her gece veya prebuild betiğini değiştirdikten sonra. `--wait` ile, iş prebuild betiğinin çıktısını yazdırır ve prebuild başarısız olduğunda başarısız olur, böylece bozuk bir betik başarısız bir CI işi olarak görünür. Örneğin, GitHub Actions'ta, `account:sandboxes:write` kapsamına sahip bir hesap belirteci ile:

```yaml
name: Sandbox prebuild
on:
  push:
    branches: [main]
  schedule:
    - cron: "0 3 * * *"
jobs:
  prebuild:
    runs-on: ubuntu-latest
    steps:
      - uses: jdx/mise-action@v2
        with:
          mise_toml: |
            [tools]
            tuist = "latest"
      - run: tuist sandbox prebuilds create ${{ github.repository }} --account my-account --xcode 27.2 --wait
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```

GitLab CI'da, projeyi `$CI_SERVER_HOST/$CI_PROJECT_PATH` ile adlandırın ve işi varsayılan dalda çalıştırın, örneğin zamanlanmış bir pipeline'dan:

```yaml
# .gitlab-ci.yml
sandbox-prebuild:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - tuist sandbox prebuilds create "$CI_SERVER_HOST/$CI_PROJECT_PATH" --account my-account --xcode 27.2 --wait
```

`TUIST_TOKEN` değişkenini maskelenmiş bir CI/CD değişkeni olarak ayarlayın. Buildkite'ta, GitHub ve GitLab'daki depolar için çalışan pipeline'ın depo URL'sini iletin:

```yaml
# .buildkite/pipeline.yml
steps:
  - label: "Sandbox prebuild"
    if: build.branch == pipeline.default_branch
    command: tuist sandbox prebuilds create "$BUILDKITE_REPO" --account my-account --xcode 27.2 --wait
```

`tuist sandbox prebuilds` ve `tuist sandbox create --repository` komutları Tuist 4.220 veya sonraki bir sürümü gerektirir. Bu GitLab CI ve Buildkite örneklerinde olduğu gibi bir GitLab projesini veya klonlama URL'sini adlandırmak Tuist 4.221 veya sonraki bir sürümü gerektirir. Hesap üyeleri ve `account:sandboxes:write` kapsamına sahip hesap belirteçleri herhangi bir yerde bir ön derleme başlatabilir:

| Nerede | Nasıl |
| --- | --- |
| CLI | `tuist sandbox prebuilds create owner/name` veya `gitlab.com/group/app` (`--xcode 27.2`, `--os macos-26`, `--wait`) |
| API | `POST /api/accounts/<account>/sandboxes/prebuilds` ile `{"repository": "owner/name", "platform": "darwin"}` (veya bir GitLab `<host>/<path>`) ve isteğe bağlı olarak `"xcode_version"` ve `"os_version"` |
| MCP | `create_prebuild` |

Bir Xcode veya macOS belirtilmediğinde, bir ön derleme deponun [sabitlediği](#repository-toolchain), veya hiçbir sürüm sabitlemediğinde varsayılan Xcode sürümünün. Belirli bir ön derleme, en yenisi yeni olsa veya son bir saat içinde bir başarısızlık olsa bile çalışır. Aynı betik ve imaj için bir ön derleme çalışırken `409` yanıtını `prebuild_in_progress` koduyla döndürür. Ön derlemeleri, betiğin çıktısıyla birlikte, şu bölümde takip edebilirsiniz **Sandboxlar → Ön Derlemeler**, `tuist sandbox prebuilds list` ve `show <id>` veya `GET /api/accounts/<account>/sandboxes/prebuilds/<id>`.

### Zamanlanmış ön derleme {#prebuild-schedule}

Tuist'in ön derlemeyi güncel tutmasını sağlamak için depoya bağlı bir projenin ayarlarını açın ve bir **Sandbox ön derlemeleri** zamanlaması seçin: her 6 saatte bir, günlük veya haftalık. Depo için Mac'ler kullanılırken, Tuist en son ön derleme bu kadar eski olduğunda ve varsayılan dal o zamandan beri değiştiğinde yeni bir ön derleme çalıştırır. Deponun [sabitlediği](#repository-toolchain) Xcode ve macOS ön derlemesi, hesap herhangi bir Mac kullanırken güncel kalır; diğer Xcode'ların ön derlemeleri yalnızca Mac'ler o depoyu ve görüntüyü kullanırken yenilenir. Her ön derleme ücretlendirildiği için zamanlama varsayılan olarak kapalıdır; hesabın birden fazla projesi depoya bağlı olduğunda en sık zamanlama geçerli olur. **Sandboxlar → Ön Derlemeler** her deponun zamanlamasını gösterir ve onu ayarlayan projeye bağlantı verir.

Proje güncelleme iznine sahip kullanıcılar ve aracılar da zamanlamayı şu yollarla değiştirebilir:

| Arayüz | Günlük zamanlama |
| --- | --- |
| CLI | `tuist project update account/project --sandbox-prebuild-interval-hours 24` |
| API | `PUT /api/projects/account/project` ile `{"sandbox_prebuild_interval_hours": 24}` |
| MCP | `update_project` ile `account_handle`, `project_handle` ve `sandbox_prebuild_interval_hours: 24` |

Her altı saatte bir için `6`, günlük için `24`, haftalık için `168` veya zamanlanmış yeniden derlemeleri devre dışı bırakmak için `0` kullanın. Alanın atlanması zamanlamayı değiştirmez. Zamanlama, bağlı deponun Linux ve macOS ön derlemeleri için geçerlidir. API'nin proje yanıtı veya MCP'nin `get_project` çağrısı ile okuyun; devre dışı bırakılmış bir zamanlama `null` olarak döndürülür. Zamanlanmış ön derlemeler normal sandbox kullanım ücretlerine tabidir.

Otomatik macOS ön derlemeleri, hesapta 24 saat boyunca hiçbir Mac oluşturulmazsa veya etkin olmazsa duraklatılır ve Mac kullanımı yeniden başladığında tekrar etkinleşir. Linux sandbox kullanımı macOS zamanlamalarını etkin tutmaz. Ön derleme çalışanları ve uzak yürütme sandbox kullanımı sayılmaz, bu nedenle ön derlemeler kendi zamanlamalarını çalışır durumda tutamaz. Linux ön derlemeleri bir arka plan zamanlamasıyla değil, sandbox'lar kullanıldığında talebe göre tetiklenir. CI işleri dahil açık ön derleme istekleri, etkin olmamaya bakılmaksızın çalışmaya devam eder; ücretlerini durdurmak için bu CI işlerini ayrı ayrı devre dışı bırakın.

### Xcode ve macOS'u sabitleme {#repository-toolchain}

Bir deponun Mac'lerinin önyükleme yaptığı her Xcode ve macOS sürümünün kendi ön derlemesi vardır. Bir çifti deponun sabitlenmiş çifti yapmak için onu aynı tabloya ekleyin:

```toml
[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
xcode = "27.2"
os = "macos-26"
```

`xcode` tam bir [Xcode](#xcode) sürümüdür ve `os` bir [macOS sürümüdür](#macos-version), `xcode_version` ve `os_version` değerlerini alır. Her ikisi de boş bırakılabilir: `xcode` olmadan Mac'ler varsayılan Xcode'u, `os` olmadan ise Xcode görüntüsünün çalıştırdığı macOS sürümünü önyükler.

- **Depo için Xcode veya macOS belirtilmeden oluşturulan bir Mac, sabitlenmiş çifti önyükler**, ve biri olmadan başlatılan bir ön derleme de aynı şekilde çalışır, örneğin `tuist sandbox prebuilds create owner/name`.
- **Kendi Xcode veya macOS sürümünü belirten bir Mac, o sürümü kullanır.** O çiftin bir ön derlemesi varsa ondan önyükler, aksi takdirde ilk komutundan önce ön derleme betiğini kendisi çalıştırır.
- **Tuist'in sunmadığı bir çift reddedilir**, başka bir araç zinciri önyüklemek yerine: depo için bir Mac veya ön derleme oluşturmak, sabitleme değişene kadar seçebileceğiniz çiftlerle başarısız olur.

Bir deponun `[sandbox.macos]` kurulumu, o depo için bir Claude Code ortamının <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">macOS kurulum betiğinin</.localized_link> yerini alır. Ön derlemeler normal macOS sandbox dakikalarını kullanır.

## Linux ve macOS {#platforms}

**Linux** Linux sandbox'ları Ubuntu 24.04 çalıştırır. Her Linux sandbox'ında 16 vCPU bulunur ve çalıştığı makinenin boşta olan çekirdeklerini kullanarak anlık olarak güçlenir, bu nedenle seçilen boyut belleği belirler:

- 2 GiB RAM (`--vcpus 1 --memory-gb 2`)
- 4 GiB RAM (`--vcpus 2 --memory-gb 4`, varsayılan)
- 8 GiB RAM (`--vcpus 4 --memory-gb 8`)
- 16 GiB RAM (`--vcpus 8 --memory-gb 16`)
- 32 GiB RAM (`--vcpus 16 --memory-gb 32`)
- 44 GiB RAM (`--vcpus 16 --memory-gb 44`)

**macOS** sandbox'ları Xcode ile Apple silicon üzerinde çalışır:

- 8 vCPU, 8 GiB RAM (varsayılan)
- 8 vCPU, 16 GiB RAM
- 8 vCPU, 24 GiB RAM

### Garantili CPU {#guaranteed-cpu}

Bir Linux sandbox'ı, belleğinin her GiB'ı için çeyrek vCPU garantisi alır (örneğin 8 GiB için 2 vCPU) ve makinesinde boşta olan çekirdekler kadar, 16 vCPU sınırına kadar ek kaynak kullanır. Bu durum, çoğunlukla bekleyen ve ardından anlık olarak derleme yapan bir ajan için uygundur. Yoğun bir makinede bile bir derleme daha istikrarlı bir CPU'ya ihtiyaç duyduğunda, sandbox oluşturulurken 1, 2, 4 veya 8 vCPU garantisi verin; sandbox, bunun ile belleğinin garantisinden daha büyük olanı alır:

| Nerede | Nasıl |
| --- | --- |
| CLI | `tuist sandbox create --guaranteed-vcpus 4` |
| API ve MCP `create_sandbox` | `"guaranteed_vcpus": 4` |

- **Garanti bir alt sınırdır, bir üst sınır değildir.** 4 garantili vCPU'ya sahip bir sandbox, çekirdekler boşta olduğunda yine de 16'ya kadar yükselir. Rekabet durumunda, her sandbox garantisi oranında CPU alır.
- **Minimum olarak faturalandırılır.** Çalışan bir sandbox, kullandığı CPU için faturalandırılır, ancak hiçbir zaman garantisinden daha azı için faturalandırılmaz.
- **Bir sandbox, ömrü boyunca garantisini korur.** Değiştirmek için yeni bir sandbox oluşturun.
- **macOS sandbox'ları her zaman tüm boyutuna sahip olur**, bu nedenle garanti almazlar.

### Bellek patlaması {#memory-bursting}

Bir Linux sandbox'ının boyutu, kendisine garanti edilen bellektir. Bir süreç daha fazlasına ihtiyaç duyduğunda, makinede yer olduğu sürece sandbox 16 GiB'a kadar büyür ve patlama sona erdikten yaklaşık 25 saniye içinde belleği makineye geri verir. Bu tavanı siz seçmezsiniz.

- **Boyutunun belleği ile kullandığı bellekten büyük olan üzerinden faturalandırılır**, , VM'sinin gerçekte tuttuğu bellek olarak ölçülür. Boştaki dosya önbelleği önce düşürülür, bu nedenle faturalandırılmaz.
- **Çalışan bir komut, yer açmak için hiçbir zaman duraklatılmaz veya sonlandırılmaz.** Bir makinede bellek yetersiz kaldığında, önce kendi boyutundan fazlasını tutan boşta sandbox'lar duraklatılır.
<!-- TODO: confirm how shapes of 16 GiB and more burst. -->

### Bir Xcode seçin {#xcode}

Her macOS sandbox'ı, oluşturulurken seçtiğiniz bir macOS sürümünde bir Xcode çalıştırır. Sandbox'lar, <.localized_link href="/guides/features/runners/images#macos">Tuist Runners</.localized_link> ile aynı görüntüleri, aynı varsayılanlarla sunar ve bir sandbox, o Xcode ve sürümle çalışan bir runner profilinin görüntüsünü başlatır, böylece bir agent CI'ınızla aynı araç zinciri ve simülatörlerle derleme yapar:

{{runner_macos_releases_table}}

`xcode_version` ile bir tane seçin (CLI'da `--xcode`), tıpkı runner profillerinde olduğu gibi tam sürümü kullanarak:

| Nerede | Nasıl |
| --- | --- |
| CLI | `tuist sandbox create --xcode 26.1.1` |
| API ve MCP `create_sandbox` | `"xcode_version": "26.1.1"` |
| Amp için Tuist Mac eklentisi | `xcode` ile `tuist_mac_start` |
| Amp orb'ları | `macos-xcode-26-1-1` orb türü (bkz. <.localized_link href="/guides/features/sandboxes/amp#xcode">Amp</.localized_link>) |
| Claude Code ve Claude Yönetilen Ajanlar | ortamdaki `xcode_version` veya Yönetilen Ajan oturumu başına (bkz. <.localized_link href="/guides/features/sandboxes/claude#xcode">Claude</.localized_link>) |
| Gemini Managed Agents | ortamdaki `xcode_version` (bkz. <.localized_link href="/guides/features/sandboxes/gemini#connect">Gemini</.localized_link>) |

- **Bir sürüm belirtilmezse**, bir Mac, tıpkı bir runner profili gibi varsayılan sürümde varsayılan Xcode'u alır veya deposunun Xcode'unu [sabitlediği](#repository-toolchain) oluşturulduğunda.
- **Tuist'in sunmadığı bir sürüm reddedilir**, ve hata mesajı seçebileceğiniz sürümleri listeler, böylece şu anda hangi sürümlerin mevcut olduğunu bilirsiniz.
- **Tuist deponuzun `.xcode-version` dosyasını okumaz.** Sürümü siz veya Mac'i talep eden ajan seçer ya da depo bunu kendi [`tuist.toml`](#repository-toolchain). MCP aracı ve Tuist Mac eklentisi, ajanalara projenin sabitlediği sürümü eşleştirmelerini söyler.
- **Bir sandbox, Xcode sürümünü ömrü boyunca korur.** Başka bir Xcode ile derlemek için yeni bir sandbox oluşturun. `xcodebuild -version` bir Mac'in hangi Xcode sürümünü çalıştırdığını gösterir.

### Bir macOS sürümü seçin {#macos-version}

Bir Xcode birden fazla macOS sürümünde sunulabilir, bu nedenle yalnızca Xcode bir Mac'in hangi macOS sürümünü çalıştıracağını belirlemez. Sürümü `os_version` ile seçin (CLI'da `--os`), runner profillerinin adlandırdığı gibi, örneğin macOS 26 Tahoe için `macos-26` veya macOS 27 Golden Gate için `macos-27`:

| Nerede | Nasıl |
| --- | --- |
| CLI | `tuist sandbox create --xcode 27.2 --os macos-26` |
| API ve MCP `create_sandbox` | `"xcode_version": "27.2", "os_version": "macos-26"` |
| Bir deponun Mac'leri ve ön derlemeleri | `os` kendi [`tuist.toml`](#repository-toolchain) |

- **Bir sürüm belirtilmezse**, bir Mac, Xcode'u sunduğunda varsayılan sürümü çalıştırır, aksi takdirde onu sunan tek sürümü çalıştırır.
- **Tuist'in sunmadığı bir çift reddedilir**, ve hata, çalıştırdığı Xcode'larla birlikte her sürümü listeler, tıpkı [yukarıdaki tablo](#xcode) gibi.
- **Bir sandbox, macOS sürümünü ömrü boyunca korur.** `sw_vers` bir Mac'in hangisini çalıştırdığını gösterir.

## Ağ erişimini kısıtla {#egress}

Bir Linux sandbox varsayılan olarak internete erişebilir. Erişebileceği kaynakları sınırlamak için ona bir çıkış izin listesi tanımlayın: IPv4 adresleri veya CIDR'ler ve etki alanları. Boş bir izin listesi yalnızca Tuist'e izin verir. Bunun dışındaki her şey reddedilir, ancak bilinmesi gereken [birkaç kısıtlama](#egress-limits) var.

| Görev | CLI | API | MCP |
| --- | --- | --- | --- |
| İzin listesiyle bir sandbox oluşturun | `tuist sandbox create --egress-allow api.github.com --egress-allow '*.githubusercontent.com' --egress-allow 203.0.113.0/24` veya `--no-internet` | `POST .../sandboxes` ile `"egress": {"domains": ["api.github.com", "*.githubusercontent.com"], "cidrs": ["203.0.113.0/24"]}` veya `"egress": {}` | `egress` ile `create_sandbox` |
| Bir sandbox'ın izin listesini değiştirin | `tuist sandbox egress set <sandbox-id> --allow github.com` (veya `--no-internet`) | `PUT .../sandboxes/{sandbox_id}/egress` ile `{"egress": {...}}` | `update_sandbox_egress` |
| Bir sandbox'ı internete açın | `tuist sandbox egress open <sandbox-id>` | `DELETE .../sandboxes/{sandbox_id}/egress` | `egress: null` ile `update_sandbox_egress` |
| Eriştiği kaynakları okuyun | `tuist sandbox egress log <sandbox-id>` (`--since-hours`, `--new`) | `GET .../sandboxes/{sandbox_id}/egress/log` (`since`) | `get_sandbox_egress_log` |

Panoda, **Sandboxes → Network** izin listesi olan hesabın tüm sandbox'larını kapsar, 30 güne kadar bir tarih aralığında. Bunun **Genel Bakış** sekmesi, hesabın [politikalarının](#egress-policies)üzerindeki zaman içindeki denemeleri sonuca göre (engellendi, engelleyecekti veya izin verildi) grafiklerle gösterir. Bunun **Hedefler** sekme, sayfada 25 tane olacak şekilde her hedefi listeler; her hedef, aldığı her sonucun (engellendi, engellenecek veya izin verildi) denemelerini ve arkasındaki sandbox'ları gösterir; bunları arayabilir, sonuca göre filtreleyebilir ve sıralayabilirsiniz. Bir hedefin sayfası, kendi denemelerini sonuca göre grafiklendirir, ona ulaşan sandbox'ları ve bir isim söz konusu olduğunda bağlandıkları adresleri ve portları listeler. **Ağ** sekmesi, bir sandbox'ın kendi sayfasında izin listesini ve trafiğinin en yeniden eskiye doğru sıralanmış bir günlüğünü gösterir; bunu arayabilir, sonuca ve türe göre filtreleyebilir ve sıralayabilirsiniz. Bir satır bir arama veya bir bağlantıyı temsil eder. 15 saniye içinde yüzlerce istek yapan bir sandbox için tekrarlar tek bir satırda toplanır ve kaç tane sayıldığı şöyle belirtilir: **×40**. İzin listesini değiştirmek için CLI, API veya MCP kullanın.

- **Bir etki alanı tam bir ad veya `*.` ile başlayan bir etki alanıdır.** `api.github.com` yalnızca bu ada izin verir. `*.githubusercontent.com`, `githubusercontent.com` ve `raw.githubusercontent.com` gibi alt etki alanlarına izin verir. Sandbox'ın ana makinesi, her bağlantının hangi siteyi istediğini kontrol eder ve doğrudan o siteye bağlanır; bu nedenle izin verilen bir etki alanı, aynı adresi paylaşan diğer sitelere erişim açmaz. Bir etki alanı 443 portunda HTTPS ve 80 portunda HTTP'ye izin verir. HTTP/3 reddedilir, bu nedenle istemciler bunun yerine TCP üzerinden HTTPS kullanır.
- **Bir adres veya CIDR, o adreste ne varsa erişime açar.** Tuist, kendisine yapılan bir bağlantının hangi siteyi istediğini kontrol etmez, bu nedenle adresler birden fazla siteye hizmet veriyorsa bir etki alanını tercih edin.
- **Diğer adlar ve adresler reddedilir.** Başka bir adrese veya siteye yapılan bağlantı anında başarısız olur; başka bir adın DNS sorgusu ise adın mevcut olmadığı yanıtını döndürür, böylece sorgu ana makineden hiç çıkmaz.
- **Tuist çalışmaya devam eder.** Sandbox her zaman Tuist sunucusuna ve hesabınızın önbelleğine erişir, bu nedenle izin listesi ne derse desin `tuist` komutları ve Tuist önbelleği çalışır. [Port URL'leri](#https-ports) ve [SSH](#ssh) sandbox'a kendi ağı üzerinden değil, ana bilgisayarı üzerinden erişir, bu yüzden çalışmaya devam ederler.
- **Bir değişiklik anında uygulanır.** Çalışan bir sandbox, yeni izin listesini saniyeler içinde alır ve artık izin verilmeyen hedeflere olan açık bağlantılarını kaybeder. Daha önce bir izin listesi yoksa veya yalnızca gözlem modundaysa, tüm web bağlantıları kapanır ve yeniden bağlanır. Duraklatılmış veya arşivlenmiş bir sandbox, devam ettiğinde bunu alır. İzin listesi duraklatmalar, devam ettirmeler ve arşivlemeler boyunca korunur.
- **[Anlık Görüntüler](#snapshots) onu devralır.** Bir snapshot'tan oluşturulan sandbox, snapshot alındığında sandbox'ın sahip olduğu izin listesini alır ve bir snapshot'tan oluşturma kendi izin listesini iletemez.
- **Yalnızca IPv4.** Sandbox'ların IPv6 adresi yoktur. Bir izin listesi en fazla 500 giriş alabilir.
- **Bir sandbox'ın izin listesini değiştirmek veya trafik günlüğünü okumak, içinde komut çalıştırmakla aynı erişim yetkisini gerektirir.** Bakınız [Erişim](#security-access). Ağ sayfası hala her üyeye hesabın hedeflerini ve onlara ulaşan sandbox'ları gösterir.
- **Bir hesap dakikada en fazla 60 değişiklik yapabilir** kendi sandbox'larının izin listelerinde ve [politikalarının](#egress-policies) birlikte ve bunların günde 50 MB'ı, ki buna yalnızca çok uzun izin listeleri ulaşır. Bunun ötesinde, bir değişiklik beklenmesi gereken süre ile birlikte bir `rate_limited` hatası alır.
- **macOS sandbox'ları henüz izin listesi kabul etmiyor.**

### İzin listesinin engelleyemediği durumlar {#egress-limits}

Tuist, bir bağlantının istediği sitenin adını okur, ancak ardından gelen verinin şifresini çözmez. Bu durum, kodun verileri dışarı göndermesi için bazı yollar bırakır:

- **İzin verilen bir site üzerinden.** `github.com` adresine erişebilen kod, kimlik bilgilerine sahip olduğu herhangi bir depoya push yapabilir.
- **İzin verilen bir sitenin arkasında.** Bazı içerik dağıtım ağları, başka bir siteyi isteyen bir bağlantı üzerinden kendi sitelerinden biri için şifrelenmiş bir istek gönderebilir. Çoğu bunu reddeder, ancak bu durum ağın politikasına bağlıdır.
- **İzin verilen bir adresteki veya CIDR'deki her şeye.**

İzin listesi ne olursa olsun, kodun sahip olmaması gereken gizli bilgileri sandbox dışında tutun.

### İzin listesini gözlem modunda oluşturun {#egress-observe}

Paket yöneticileri ve derleme araçları, bir registry ve onun CDN'i gibi tahmin edeceğinizden daha fazla ana bilgisayara erişir. Gözlem modu bunları bulur: sandbox internet erişimini korur ve günlüğü, izin listesinin neyi engelleyeceğini işaretler.

1. Sandbox'ı bir izin listesiyle veya `--no-internet` ile `--egress-observe` kullanarak oluşturun (API ve MCP: `egress` içinde `"mode": "observe"`). Veya çalışan bir sandbox'ı `tuist sandbox egress set <sandbox-id> --observe` ile değiştirin..
2. İşi bir kez çalıştırın.
3. `tuist sandbox egress log <sandbox-id>` komutunu çalıştırın. Sandbox'ın aradığı her adı ve bağlandığı her adresi `allowed`, `would block` veya `denied`, ve ulaştığı her şeyi zorunlu kılan `tuist sandbox egress set` komutunu yazdırır. API ve MCP buna `suggested_egress` olarak yanıt verir..

- **Günlük bağlantıları kaydeder, içeriklerini değil.** Adı veya adresi, portu, protokolü, kararı ve bir sayacı saklar ve asla gönderilen veriyi saklamaz.
- **Günlük, izin listesine sahip sandbox'ları kapsar**, uygulanan veya gözlemlenen, ve 30 gün boyunca saklanır. Aramalar ve bağlantılar, gerçekleştikten yaklaşık 15 saniye sonra görünür.

### İzin listelerini politika olarak yeniden kullanın {#egress-policies}

Bir politika, hesabınızdaki herhangi bir Linux sandbox'ının alabileceği, örneğin CI işlerinizin ihtiyaç duyduğu ana makineler için `ci-github` gibi adlandırılmış bir izin listesidir. Bir politika hesabın varsayılanı olabilir; bu durumda, oluşturma işlemi başka bir politika veya kendi izin listesini belirtmediği sürece bir Linux sandbox bu varsayılanı alır. Claude, Gemini ve Devin oturumlarının Linux sandbox'ları ve Amp orb'ları da siz [o aracı için başka bir politika seçmezseniz](#egress-agents).

| Görev | CLI | API | MCP |
| --- | --- | --- | --- |
| Politikaları listele | `tuist sandbox egress policies list` | `GET .../sandboxes/egress-policies` | `list_sandbox_egress_policies` |
| Bir politika oluştur | `tuist sandbox egress policies create ci-github --allow api.github.com --allow '*.githubusercontent.com'` (`--no-internet`, `--observe`, `--default`) | `name` ile `POST .../sandboxes/egress-policies`, `egress` ve `default` | `create_sandbox_egress_policy` |
| Bir politikayı değiştir | `tuist sandbox egress policies update ci-github --allow github.com` (`--default`, `--no-default`, `--name`) | `PATCH .../sandboxes/egress-policies/{policy}` | `update_sandbox_egress_policy` |
| Bir politikayı sil | `tuist sandbox egress policies delete ci-github` | `DELETE .../sandboxes/egress-policies/{policy}` | `delete_sandbox_egress_policy` |
| Bir politika ile sandbox oluştur | `tuist sandbox create --egress-policy ci-github` | `POST .../sandboxes` ile `"egress_policy": "ci-github"` | `create_sandbox` ile `egress_policy` |
| Bir sandbox'ı bir politikaya geçir | `tuist sandbox egress set <sandbox-id> --policy ci-github` | `PUT .../sandboxes/{sandbox_id}/egress` ile `{"egress_policy": "ci-github"}` | `update_sandbox_egress` ile `egress_policy` |

Panoda, **Sandboxes → Network** politikaları listeler ve yöneticiler bunları burada oluşturur, düzenler ve siler. **Ağ** sekmesi, bir sandbox'ın sayfasında uyduğu politikayı gösterir.

- **Bir sandbox, kuralları aldığında politikanın kurallarını kopyalar.** Bir politikayı düzenlemek yalnızca sonradan oluşturulan veya o politikaya geçirilen sandbox'ları etkiler, böylece devam eden işler kesintiye uğramaz. Bir politikayı silmek, onu kullanan sandbox'ları mevcut kurallarıyla bırakır.
- **Anlık görüntüler politikayı takip eder.** Bir politikaya bağlı sandbox'ın anlık görüntüsünden oluşturulan sandbox, oluşturulduğu anda o politikanın kurallarını aynen devralır; politika silindiğinde ise anlık görüntüdeki kopyayı kullanır.
- **Bir sandbox'ın kendi kuralları bağlantıyı sonlandırır.** Bir sandbox'ın izin listesini doğrudan değiştirmek, artık bir politikaya bağlı olmadığı anlamına gelir.
- **Politikaları yalnızca yöneticiler oluşturur, değiştirir ve siler.** Üyeler bunları listeleyebilir ve kendi sandbox'larına atayabilir. İsimler küçük harfler, rakamlar ve tirelerden oluşur ve bir hesap en fazla 100 politika içerebilir.
- **`"egress": null` interneti korur** API üzerinden oluşturma sırasında, hesabın bir varsayılan politikası olsa bile. macOS sandbox'ları varsayılan politikayı takip etmez.

### Aracı oturumları için politikalar {#egress-agents}

Bağladığınız her aracı, yeni oturumlarının Linux sandbox'ları için kendi politikasına sahip olabilir. Yöneticiler bunu **Ayarlar → Entegrasyonlar**, her Claude veya Gemini ortamının yanında, Devin'in altında veya Amp'in orb sağlayıcısının altında seçer. Bir Claude Code ortamı için `egress_policy_id` değerini `PATCH .../sandboxes/agent-environments/{agent_environment_id}` ile ayarlayın. Kendi politikası olmayan bir aracı hesabın varsayılanını alır; politikasını sildiğiniz aracılar da aynı şekilde varsayılanı alır.

Bir oturum, politika ne derse desin her zaman Tuist'e ve kendi aracısının ihtiyaç duyduğu ana makinelere erişir:

| Aracı | Her zaman izin verilir |
| --- | --- |
| Claude Code | `api.anthropic.com`; bu aynı zamanda Git trafiğini de taşır |
| Claude Managed Agents | `api.anthropic.com` ve oturum bir GitHub deposu belirttiğinde `github.com` |
| Gemini Managed Agents | `generativelanguage.googleapis.com` |
| Devin | `*.devin.ai` ve Devin'in oturuma atadığı ağ geçidi |
| Amp orb'ları | `ampcode.com`, `tunnel.ampcode.com`, `static.ampcode.com` ve `github.com` |

- **`github.com`, GitHub'ın tamamı anlamına gelir**, yalnızca oturumun deposu değil, bu nedenle ona erişen bir aracı, kimlik bilgilerine sahip olduğu bir depoya da push işlemi yapabilir.
- **Diğer her şey politikada yer almalıdır**, paket kayıt defterleri veya başka bir Git ana makinesi gibi. Bir politikayı uygulamadan önce oturumlarınızın nelere eriştiğini bulmak için [gözlem modunu](#egress-observe) kullanın.
- **Devin kendi politikasını ayarlayabilir.** Bir oturumun <.localized_link href="/guides/features/sandboxes/devin#network-policy">Devin ağ politikası</.localized_link> sizinkinin yerine geçer.
- **Mevcut oturumlar kendi kurallarını korur.** Yeni bir seçim, sonrasında başlayan oturumlar için geçerlidir. Bir deponun anlık görüntüsünü hazırlayan kurulum betikleri ve ön derlemeler politika olmadan çalışır.

## Kalıcı sandbox'lar {#persistent}

Kalıcı sandbox, size ait bir Linux makinesidir: süresi yoktur, kullanılmadığında uyur ve tekrar kullandığınızda uyanır. Uzun ömürlü bir geliştirme makinesi veya günlerce aynı makineye dönen bir ajan için kullanın; örneğin <.localized_link href="/guides/features/sandboxes/t3-code">T3 Code</.localized_link>..

| Görev | CLI | API | MCP |
| --- | --- | --- | --- |
| Bir tane oluşturun | `tuist sandbox create --persistent` | `POST /api/accounts/{account_handle}/sandboxes` ile `{"persistent": true}` | `create_sandbox` ile `persistent: true` |
| Bir ay uyuduktan sonra silin | `tuist sandbox create --persistent --retention-days 30` | `{"persistent": true, "retention_days": 30}` | `create_sandbox` ile `persistent: true, retention_days: 30` |
| Uyumasına izin veren bir sunucu çalıştırın | `tuist sandbox exec <sandbox-id> --background -- <command>` | `POST .../sandboxes/{sandbox_id}/commands` ile `{"background": true}` | `background: true` ile `start_sandbox_command` |
| URL'si açıldığında uyandırın | `tuist sandbox expose <sandbox-id> <port> --wake` | `PUT .../sandboxes/{sandbox_id}/ports/{port}?wake=true` | `wake: true` ile `expose_sandbox_port` |

- **Boştayken uyur.** Çalışan bir komut, exec veya SSH oturumu olmadığında, diğer tüm sandbox'lar gibi duraklar. Birkaç saat duraklatıldıktan sonra dosyaları ve mümkün olduğunda belleği nesne depolamaya taşınır; böylece uyurken herhangi bir ana makinenin diskinde yer kaplamaz.
- **Herhangi bir komut onu uyandırır.** Duraklatılmış bir sandbox bir saniyeden kısa sürede devam eder. Depolamada uyuyan bir sandbox, yeterli alanı olan herhangi bir ana makinede medyan değerde yaklaşık 15 saniyede, 90. yüzdelik dilimde ise 45 saniyede geri yüklenir; belleği depolandığında çalışan süreçlerini korur, aksi takdirde dosyalarıyla birlikte başlatılır.
- **Arka plan komutları onu uyanık tutmaz.** `background: true` kullanarak bir geliştirme sunucusu veya bir ajan sunucusu gibi uzun ömürlü bir sunucu başlatın: zaman aşımı yoktur, 24 saatlik sınırda iptal edilmez ve sandbox'ın uyumasını engellemez. Süreç, sandbox ile birlikte uyku moduna geçer ve belleği depolandığı sürece uyandığında çalışmaya devam eder. Herhangi bir Tuist kimlik bilgisi almaz, bu nedenle hesabınızın önbelleğini kullanamaz. Arka plan komutları yalnızca kalıcı sandbox'lar içindir ve `timeout_ms` parametresi almaz..
- **Açık bir bağlantı noktası onu uyandırabilir.** `wake=true` ile bir bağlantı noktasını açın; bu bağlantı noktasının URL'sine yapılan istekler, sandbox'ın uyku modunda olduğunu bildirmek yerine onu uyandırır ve sandbox devam ederken veya geri yüklenirken istek bekletilir. Sandbox uyandığında uygulamanın çalışır durumda olması için bunu bir arka plan komutuyla eşleştirin. URL'ye erişebilen herkes, bağlantı noktası herkese açık olduğunda internetteki herhangi biri de dahil olmak üzere, sandbox'ı uyandırabilir ve çalıştığı süre boyunca ücretlendirilirsiniz.
- **Etkinlik olmaması nedeniyle asla silinmez**, yalnızca siz sildiğinizde veya hesabınız silindiğinde silinir, ancak oluştururken `retention_days` ayarladıysanız bu durum değişir: bu durumda, uykuda geçirdiği gün sayısı bu değere ulaştığında silinir. Hata vermiş olanlar ise yine 30 gün sonra silinir.
- **Her seferinde en fazla 24 saat çalışır.** Duraklamadan 24 saat boyunca çalışmış kalıcı bir sandbox'ın komutları iptal edilir ve dosyalarıyla birlikte, bir Amp Orb gibi duraklatılır; bir sonraki komut onu uyandırır.
- **Bir haftadır kullanmadığınız bir sandbox daha uzakta uyur.** Yedi gün uyuduktan sonra, arşivi yedekli kopyalarla nesne depolamaya taşınır ve onu uyandırmak biraz daha uzun sürebilir.
- **Bir kullanım ömrü yoktur**, bu nedenle `lifetime_seconds` almaz ve genişletilecek bir şey yoktur. Komutlar kendi zaman aşımlarını korur.
- **Yalnızca Linux.** Bir Mac'in belleği yalnızca onu kaydeden ana makinede geri yüklenebilir, bu nedenle macOS sandbox'ları kullanım ömürlerini korur.
- **Uyurken depolama alanı için ödeme yaparsınız.** Bakınız [Fiyatlandırma](#pricing).

## Anlık Görüntüler {#snapshots}

Bir anlık görüntü, bir sandbox'ın dosyalarını kaydeder, böylece bunlarla başlayan yeni sandbox'lar oluşturabilirsiniz: bir projeyi bir kez kurun ve ardından her agent görevine onun yeni bir kopyasını verin. Sandbox'ın disklerini tutar, belleğini değil, bu nedenle yeni bir sandbox'taki işlemler sıfırdan başlar.

| Görev | CLI | API | MCP |
| --- | --- | --- | --- |
| Bir sandbox'ın anlık görüntüsünü al | `tuist sandbox snapshots create <sandbox-id>` (`--name`, `--expires-in-hours`) | `POST /api/accounts/{account_handle}/sandboxes/{sandbox_id}/snapshots`, isteğe bağlı olarak `name` ve `expires_in_seconds` ile | `create_sandbox_snapshot` |
| Bir anlık görüntüden sandbox oluştur | `tuist sandbox create --snapshot <snapshot-id>` | `POST /api/accounts/{account_handle}/sandboxes` komutunu `{"snapshot_id": "<id>"}` ile kullanın | `snapshot_id` ile `create_sandbox` |
| Anlık görüntüleri listele veya göster | `tuist sandbox snapshots list`, `show <snapshot-id>` | `GET .../sandboxes/snapshots`, `GET .../sandboxes/snapshots/{snapshot_id}` | `list_sandbox_snapshots`, `get_sandbox_snapshot` |
| Bir anlık görüntüyü sil | `tuist sandbox snapshots delete <snapshot-id> --yes` | `DELETE .../sandboxes/snapshots/{snapshot_id}` | `delete_sandbox_snapshot` |

- **Sandbox çalışmaya devam eder.** Çalışan bir Linux sandbox'ı, diskleri kaydedilirken kısa süreliğine duraklatılır ve işlemleri devam eder. Çalışan bir Mac yeniden başlar, bu nedenle işlemleri durur.
- **Bir anlık görüntü, sandbox'ın çalıştığı ana makineye kaydedilir.** O ana makinede disk alanı yetersiz olduğunda, sunucu orada yer açmak için 25 saniyeye kadar zaman harcar. Ana makinede hala yeterli alan yoksa, istek `host_disk_full` hatasıyla başarısız olur ve sandbox değişmeden kalır. Birkaç dakika sonra tekrar deneyin.
- **Yeni bir sandbox, anlık görüntünün platformunu, imajını, disk boyutunu ve [çıkış izin listesini](#egress).** Yine de onun şeklini ve ömrünü seçebilirsiniz.
- **Bir anlık görüntüden oluşturulan sandbox her zaman dosyalarını içerir.** Bir anlık görüntünün durumu, depolamaya yüklenene kadar (genellikle birkaç dakika içinde) `saving` olarak kalır ve herhangi bir host onu geri yükleyebilir hale geldiğinde `ready` olur. `saving` durumundayken yalnızca onu kaydeden host bu anlık görüntüyü kullanabilir: eğer söz konusu host'ta yer yoksa, oluşturma işlemi 25 saniyeye kadar bekler ve ardından `snapshot_host_busy` hatasıyla başarısız olur. Yeni bir anlık görüntüden birden fazla sandbox oluşturmadan önce `ready` durumunu bekleyin. Diğer tüm hatalar `snapshot_restore_failed` hatasını döndürür. Bu durumların hiçbirinde yerine boş bir sandbox oluşturulmaz.
- **Bir anlık görüntü varsayılan olarak bir hafta saklanır.** Bir saatten 30 güne kadar saklamak için `expires_in_seconds` değerini ayarlayın. Bir hesap en fazla 20 anlık görüntü tutar.
- **Yalnızca CLI, API veya MCP ile oluşturduğunuz sandbox'ların anlık görüntüsü alınabilir**, içlerinde komut çalıştırabilen biri tarafından. Bir anlık görüntüden sandbox oluşturmak, alındığı sandbox'ın içine erişmekle aynı kurala uyar, bunun yanı sıra [yalnızca oluşturucu erişimi](#creator-only).

## Fiyatlandırma {#pricing}

Sandbox'lar çalıştıkları sürece ödeme yaparsınız. Duraklatılmış ve arşivlenmiş sandbox'lar ve diskleri ücretsizdir, bunun istisnası [kalıcı sandbox](#persistent) depolamada uyuyan bir sandbox'tır. Anlık görüntüler şimdilik ücretsizdir.

- **macOS**: $sandbox'ın boyutundan bağımsız olarak, bir macOS runner dakikası gibi dakika başına 0,05. Bir Mac en fazla iki sandbox'a ev sahipliği yapar, bu nedenle daha küçük boyutlar aynı maliyete sahiptir.
- **Linux**: Linux runner fiyat listesine göre fiyatlandırılır; vCPU-saat başına 0,048$ ve bellek için GiB-saat başına 0,006$. Bir Linux sandbox'ı kullandığı CPU üzerinden faturalandırılır, ancak hiçbir zaman kendi [garantisinin](#guaranteed-cpu)altında ve boyutunun belleği üzerinden faturalandırılır; VM'si daha fazlasını barındırıyorsa daha fazla ücret alınır. 2 vCPU / 8 GiB saatlik kullanım, 2 vCPU / 8 GB Linux runner'daki bir saatle aynı maliyettir, 0,144$.
- **<.localized_link href="/guides/features/simulators">Bulut simülatörleri ve emülatörleri</.localized_link>**: $Her iOS simülatörü veya Android emülatörü için açılışından silinene kadar dakikada 0,02. Üzerinde çalıştığı Mac veya Linux makinesi faturalandırılmaz. Bir iOS simülatör dakikası 0,4 ücretsiz macOS dakikası tüketir, bu nedenle 100 ücretsiz macOS dakikası 250 simülatör dakikasını karşılar; bir emülatör dakikası ise ücretsiz Linux dakikalarını kendi değeri üzerinden tüketir. Kullanım sayfası, simülatörleri ayrı bir kartta gösterir.
- **Kalıcı sandbox depolama alanı**: size ait [kalıcı sandbox'ların](#persistent) depolamada uyuyan arşivleri toplamda 10 GiB'ye kadar ücretsizdir, ardından depolanan boyutlarına göre kalan kısım için GiB-ay başına 0,03$ ücretlendirilir. Bir ay boyunca saklanan her biri 20 GiB boyutundaki iki uyuyan sandbox (40 − 10) × 0,03$ = 0,90$ maliyet yaratır.

Sandbox'lar, hesabınızın aylık ücretsiz <.localized_link href="/guides/features/runners">runner</.localized_link> dakikalarını, yani 100 macOS dakikasını ve 2.500 Linux dakikasını runner'larla paylaşır. Bir Mac dakikası bir ücretsiz macOS dakikası tüketir. Linux kullanımı, dakikası $0.0024 değerinden ücretsiz Linux dakikalarını tüketir. Sandbox kullanımı faturanızda runner compute olarak görünür ve hesabınızdaki Kullanım sayfası bunu ay ay gösterir.

Ücretsiz bir hesap kotasını tükettiğinde, Tuist çalışan komutları iptal eder ve bir sonraki kullanım kontrolünde sandbox'larını duraklatır. Duraklatılan sandbox'lar dosyalarını olağan [saklama süresi](#security-retention). Gelecek ay veya yükseltme yaptıktan sonra sandbox'ları yeniden oluşturabilir ve devam ettirebilirsiniz.

tuist.dev'de ücretsiz kullanım hakkı kişi başı bir tanedir: doğrulanmış her Amp oluşturucusu, UTC takvim ayı içinde bir Tuist hesabında, o ay içinde Orb çalıştırdığı ilk hesap olmak üzere ücretsiz olarak Orb çalıştırabilir. Aynı ay içinde başka bir ücretsiz hesapta çalıştırdıkları Orb'lar duraklatılır ve oluşturulamaz veya devam ettirilemez. Ücretli hesaplar ve aktif runner denemeleri bu kısıtlamadan muaftır. Başka bir hesap kullanmanız gerekirse, o hesabı yükseltin veya faturalandırma incelemesi için destek ekibiyle iletişime geçin.

Her hesap dakikada en fazla 10 sandbox oluşturabilir. [İletişime geçin](mailto:contact@tuist.dev) daha yüksek sınırlara ihtiyacınız olduğunda.

## Üye başına sandbox sınırı {#member-limit}

Kuruluşunuzun sandbox sınırları tüm üyelerini birlikte kapsar. Bir üyenin tüm sınırı kullanmasını engellemek için bir kuruluş yöneticisi, her üyenin aynı anda çalıştırabileceği sandbox sayısını da sınırlayabilir:

- **Pano**: Ayarlar → Sandboxes. Etkinleştir **Üye başına çalışan sandbox sayısını sınırla**, sayıyı girin ve kaydedin.
- **CLI**: `tuist sandbox settings update --member-limit on --running-per-member 2`. `tuist sandbox settings` mevcut ayarları gösterir.
- **API ve MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` ile `member_limit_enabled` ve `running_sandboxes_per_member`, veya `update_sandbox_settings` aracı.

Sınır, Linux sandbox'larını ve Mac'leri birlikte sayar. Duraklatılmış ve arşivlenmiş sandbox'lar sayılmaz, bu nedenle sınırda olan bir üye başka bir tane başlatmak için birini duraklatabilir veya silebilir. Bir sandbox, onu oluşturan üyenin kotasından düşer; bu oluşturma işlemi kontrol paneli, CLI, API veya MCP, Tuist'in onlar için başlattığı bir aracı oturumu veya doğrulanmış e-postası hesaplarıyla eşleşen bir Amp Orb aracılığıyla yapılmış olabilir. Amp, Tuist'e bir Orb'u kimin başlattığını ancak başladıktan yaklaşık bir dakika sonra söyler, bu nedenle o zamana kadar yaratıcısı henüz bilinmeyen Orb'lar tek bir üyenin sınırını paylaşır; başlatılamayan bir Orb, organizasyonun sınırlarında olduğu gibi yer açılana kadar bekler. Hesap belirteci ile oluşturulan sandbox'lar ve Claude Code oturumları bir üyeye bağlanamaz, bu nedenle onlar için yalnızca organizasyonun sınırları geçerlidir. Sınıra ulaşan bir üye `member_limit` hatası alır. Sınırı devre dışı bırakmak, bu sayıyı bir sonraki sefer için korur.

Bu sınır, her üyenin aynı anda çalıştırabileceği sandbox sayısını sınırlar. Aylık ne kadar harcama yapacaklarını sınırlamaz; bu harcamaları kuruluşunuz tek bir hesap üzerinden öder.

## Sandbox erişimini oluşturucusuyla sınırlayın {#creator-only}

Varsayılan olarak, organizasyondaki herhangi bir üye organizasyonun sandbox'larında komut çalıştırabilir. Organizasyon yöneticisi bu yetkiyi her sandbox için yalnızca onun oluşturucusuyla sınırlayabilir:

- **Pano**: Ayarlar → Sandboxes. Etkinleştir **Sandbox erişimini oluşturucusuyla sınırlayın**.
- **CLI**: `tuist sandbox settings update --creator-only on`.
- **API ve MCP**: `PATCH /api/accounts/{account_handle}/sandboxes/settings` ile `creator_only_access` veya `update_sandbox_settings` aracı.

Açıkken, bir sandbox üzerinde yalnızca onu oluşturan kişi komut çalıştırabilir, dosyalarını okuyup yazabilir, portlarını yönlendirebilir veya dışarı açabilir, içinde terminal açabilir, simülatörlerini kullanabilir ve değiştirebilir [Bir Amp orb veya Claude Code oturumu gibi bir entegrasyona hizmet veren sandbox'lar, o oturumun işini ve kimlik bilgilerini barındırır: üyeler bunları görebilir, duraklatabilir, devam ettirebilir, arşivleyebilir ve silebilir, ancak yalnızca yöneticiler içlerinde komut çalıştırabilir, dosya yükleyebilir ve](#egress) veya CLI, API ve MCP aracılığıyla trafik günlüğünü okuyabilir. Buna yöneticiler de dahildir: üyeler ve yöneticiler hâlâ her sandbox'ı listeleyebilir, görebilir, duraklatabilir, devam ettirebilir, arşivleyebilir ve silebilir, ancak başkasının oluşturduğu bir sandbox'ın içine erişemez. Bir hesap token'ı ile oluşturulan bir sandbox'a yalnızca aynı token ile erişilebilir. Token kaydedilmeden önce oluşturulan sandbox'lar ve bir Amp orb veya Claude Code oturumu tarafından kendi kimlik bilgileriyle oluşturulanlar bir oluşturucu belirtmez, bu nedenle ayar açıkken hiç kimse içlerine erişemez. Bir entegrasyona hizmet veren sandbox'lar kendi kuralını korur: içlerine yalnızca yöneticiler erişebilir. Reddedilen bir istek `forbidden` hatası alır.

## Kurulum süresini ve toplam maliyeti ölçme {#measure-value}

Tek bir depo ve onun normal derleme veya test komutuyla başlayın. Aynı commit, araç zinciri, makine yapısı ve komutu, uyumlu bir paylaşımlı önbelleği etkinleştirme veya bir [hazır Mac](#ready-macs). Bu senaryoları ayrı ayrı kaydedin:

- **Depo anlık görüntüsü olmayan yeni sandbox:** kapasite beklemeleri, önyükleme, checkout, kurulum ve derleme dahil olmak üzere istekten ilk başarılı derlemeye kadar geçen süre.
- **Eşleşen bir depo anlık görüntüsüne sahip yeni Mac:** aynı uçtan uca süre, artı anlık görüntü commit'i ve hazırlık maliyeti. Eksik bir anlık görüntü bunun yerine ilk kullanım yolunu izler.
- **Devam ettirilen oturum:** korunan dosyalar ve derleme çıktılarıyla devam ettirmeden başarılı derlemeye kadar geçen süre. Bu bir soğuk başlatma sonucu değildir.
- **Mevcut bir oturumda kaynak değişikliği:** temsili bir düzenlemeden sonra senkronizasyon ve derleme süresi; varsa gözlemlenen önbellek isabetleri, ıskalamaları ve aktarımlar.

Her senaryoyu tekrarlayın ve örneklem sayısını, medyanı ve gözlemlenen en yavaş süreyi, kayıtlara hatalar ve kapasite reddlerini de dahil ederek raporlayın. Anlık görüntü durumunu ve önbellek durumunu açık tutun: korunan derleme çıktıları, geri yüklenen anlık görüntü çıktıları ve uzak önbellek indirmeleri farklı yeniden kullanım biçimleridir. Hızlı bir tekrarlanan derleme, hızlı ilk kullanımı garanti etmez.

Çalışan sandbox kullanımı, ön derlemeler, önbellek trafiği ve kalan tüm CI ücretleri dahil olmak üzere aynı iş yükü için toplam ücretleri karşılaştırın. Şunu kullanın: [faturalandırma koşullarını](#pricing) ve hesabınızın Kullanım sayfasını; Linux CPU garantileri aynı zamanda faturalandırma alt sınırlarıdır. Duraklatılmış sandbox'lar çalışan hesaplama ücretlerine tabi olmaz, ancak bu tek başına daha düşük bir toplam fatura anlamına gelmez. <.localized_link href="/guides/features/cache">önbellek kılavuzundaki</.localized_link> derleme sistemine özgü ön koşulları göz önünde bulundurun; bir Linux veya macOS VM'si, araç zincirleri arasında özellik eşitliği olduğu anlamına gelmez.

## Güvenlik {#security}

### Yalıtım {#security-isolation}

- Her sandbox, kendi çekirdeğine sahip bağımsız bir sanal makinedir. Sandbox'lar birbirleriyle veya CI işleriyle dosya sistemi, bellek veya işlem paylaşmaz.
- Sandbox'lar, Tuist tarafından yönetilen ve <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> ile aynı filoya ait olan özel makinelerde çalışır..
- Bir sandbox, siz veya hesabınızın [varsayılan politikası](#egress-policies) ona bir [çıkış izin listesini](#egress), bu da bir Linux sandbox'ı belirttiğiniz adres ve etki alanlarıyla veya yalnızca Tuist ile sınırlar. Bir izin listesinin [kısıtlamaları](#egress-limits)olduğundan, bir agent'ın buradan erişebileceklerine tıpkı bir CI işinde olduğu gibi yaklaşın.
- Sandbox'lar birbirine, çalıştıkları ana bilgisayarlara veya Tuist'in dahili hizmetlerine erişemez.

### Şifreleme {#security-encryption}

- **Aktarım sırasında:** CLI, API veya MCP aracılığıyla bir sandbox'a gönderdiğiniz veya oradan aldığınız her şey TLS üzerinden iletilir.
- **Diskler ve bellek:** Linux ve macOS'te, bir sandbox'ın diskleri ve duraklatılmış bir sandbox'ın belleği her makinede şifrelenmiş bir birimde bulunur. Her makinenin kendi anahtarı vardır ve Tuist sunucuları makine başlatıldığında bu anahtarı serbest bırakır.
- **Linux arşivleri ve anlık görüntüleri** , yüklenmeden önce makinede hesabınıza özel bir anahtarla şifrelenir, böylece nerede saklanırlarsa saklansınlar şifreli kalırlar.
- **macOS arşivleri ve anlık görüntüleri** depolama alanının kendi şifreleme ayarlarını izler. Tıpkı Linux'ta olduğu gibi, hesabınıza özel bir anahtar desteği de yakında geliyor.
- **Entegrasyon kimlik bilgileri**, Amp sağlayıcı token'ı veya Claude ya da Gemini ortam anahtarı gibi bilgiler şifrelenerek saklanır ve bir daha asla gösterilmez.

Hesabınız yapıtlarını kendi S3 bucket'ında saklıyorsa, sandbox arşivleri de yukarıda belirtildiği gibi şifrelenmiş olarak oraya gider ve bu bucket'ın kendi ayarları ek olarak uygulanır.

### Veri saklama {#security-retention}

- **Bir komutun kaydı** (komut, çalışma dizini, durumu ve çıkış kodu) tamamlandıktan sonra 7 gün boyunca saklanır. Tuist, bir komuta ilettiğiniz ortam değişkenlerini saklamaz.
- **Bir komutun stdin, stdout ve stderr** sandbox'ın kendi disk üzerinde kalır ve sandbox ile birlikte silinir.
- **30 gün boyunca duraklatılmış veya hata vermiş bir sandbox silinir**, diskleri ve arşiviyle birlikte. [Kalıcı sandbox'lar](#persistent) ne kadar uzun sürerse sürsün uyudukları sürece saklanırlar, siz silene kadar; hata vermiş olanlar 30 gün sonra silinir. Amp orbları Amp kurallarını izler: Linux orbları Amp silene kadar saklanır, macOS orbları ise 7 gün sonra silinir.
- **Bir anlık görüntü varsayılan olarak bir hafta saklanır.** Bakınız [Anlık Görüntüler](#snapshots).
- **Bir sandbox'ı silmek disklerini, belleğini ve arşivini siler.** İşiniz bittiğinde sandbox'ları silerek içeriklerini daha hızlı temizleyebilirsiniz.

### Erişim {#security-access}

- Sandbox'lar bir hesaba aittir ve hesabın herhangi bir üyesi bunları kullanıp yönetebilir; ancak bir yönetici [erişimi oluşturucusuyla sınırlamazsa](#creator-only). Hesap belirteçlerinin komut çalıştırmak veya çıktılarını okumak için `account:sandboxes:write` kapsamına ihtiyacı vardır.
- değiştirebilir veya trafik günlüklerini okuyabilir. Yalnızca yöneticiler entegrasyonları bağlar. Bir entegrasyondan gelen oturumlar, yalnızca entegrasyonun bağlı olduğu hesabın sandbox'larına erişir. [Bir Amp orb veya Claude Code oturumu gibi bir entegrasyona hizmet veren sandbox'lar, o oturumun işini ve kimlik bilgilerini barındırır: üyeler bunları görebilir, duraklatabilir, devam ettirebilir, arşivleyebilir ve silebilir, ancak yalnızca yöneticiler içlerinde komut çalıştırabilir, dosya yükleyebilir ve](#egress) değiştirebilir veya trafik günlüklerini okuyabilir. Yalnızca yöneticiler entegrasyonları bağlar. Bir entegrasyondan gelen oturumlar, yalnızca entegrasyonun bağlı olduğu hesabın sandbox'larına erişir.
- Altyapı erişimine sahip az sayıda Tuist mühendisi, hizmeti işletirken veya bir sorunu araştırırken sandbox verilerine erişebilir.

Bir güvenlik açığı bildirmek için [incidents@tuist.dev](mailto:incidents@tuist.dev). Diğer güvenlik soruları için [contact@tuist.dev](mailto:contact@tuist.dev).
