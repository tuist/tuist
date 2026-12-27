---
{
  "title": "Bulut simülatörleri",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "iOS simülatörlerini ve Android emülatörlerini Tuist makinelerinde başlatın; panelden, CLI'dan, API'den veya MCP üzerinden bir ajanla yönetin ve Önizlemelerinizi bunlara yükleyin."
}
---
# Bulut simülatörleri {#cloud-simulators}

Bulut simülatörü, kendi makineniz yerine Tuist makinelerinde çalışan bir iOS simülatörü veya Android emülatörüdür. Bir cihaz istersiniz, Tuist onu başlatır ve siz veya bir kodlama ajanı onu her yerden yönetebilirsiniz: dokunun, yazın ve kaydırın, erişilebilirlik ağacını okuyun, ekran görüntüleri alın, ekranı kaydedin, uygulamanın günlüklerini okuyun veya tarayıcıda canlı olarak izleyin.

Üzerinde çalıştığı makineyi siz oluşturmaz veya yönetmezsiniz. Tuist, hesabınızdaki iOS simülatörlerinden dörde kadarını tek bir Mac'e yerleştirir, her Android emülatörüne kendi Linux makinesini tahsis eder ve işiniz bittiğinde bunları siler. Her simülatör için dakika başına ödeme yaparsınız.

Bulut simülatörleri, uygulamanızı bir <.localized_link href="/guides/features/previews">Önizleme</.localized_link> olarak veya kendi derlediğiniz bir uygulama olarak çalıştırır. Bunları bir Mac olmadan bir pull request derlemesini denemek, bir ajanın kendi değişikliklerini kontrol etmesine izin vermek veya bir ekip arkadaşına bir hatayı göstermek için kullanın.

## Simülatör oluşturma {#create}

Hesaptaki herhangi bir üye simülatör oluşturabilir. Görüntüleyiciler bunları görebilir ancak oluşturamaz veya kullanamaz.

| | iOS simülatörü | Android emülatörü |
| --- | --- | --- |
| Çalıştığı ortam | Bir Mac, Mac başına en fazla 4 | Kendi Linux makinesi |
| Cihazlar | iPhone ve iPad'ler | `pixel_7` |
| Varsayılan cihaz | `iPhone 18 Pro` | `pixel_7` |
| İşletim Sistemi | iOS 27.3 (varsayılan), 27.2, 27.0 | Android 14 (API 34) |
| Hazırlanma süresi | Yaklaşık bir dakikaya kadar | Yaklaşık 25 saniye |

Tuist, birkaç varsayılan cihazı (`iPhone 18 Pro` ve `pixel_7`) önceden başlatılmış halde tutar, bu nedenle bir oluşturma işlemi genellikle bunlardan birini alır ve yaklaşık bir saniye içinde yanıt verir. Hesabınızın zaten çalıştırdığı bir Mac'teki yeni bir iOS simülatörü saniyeler sürer. Ana makineler meşgul olduğunda, bir oluşturma işlemi birkaç dakika sürebilir.

### Panelden {#create-dashboard}

Açın **Simülatörler** hesabınızın kenar çubuğunda açın ve **Simülatör oluştur**. Platformu, cihazı ve iOS için çalışma zamanını seçin, ardından **Oluştur**. Simülatör sayfası açılır ve cihaz başlar başlamaz görüntülenir.

Bir Önizleme çalıştırmak için onu açın ve **Çalıştır**, ardından **Tarayıcıda**. Tuist, oluşturduğunuz o platforma ait hala çalışmakta olan en yeni simülatörü kullanır veya yeni bir tane oluşturur, ardından Önizlemeyi üzerine yükler ve başlatır.

### CLI'dan {#create-cli}

`tuist simulator` komutları Tuist 4.221 veya sonraki bir sürümü gerektirir. Oturum açın, ardından bir simülatör oluşturun:

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

Komut, simülatör hazır olduğunda simülatörün kimliğini yazdırır. Bir Android emülatörü için `--platform android`, başka bir cihaz için `--device` (örneğin `--device "iPad Air 11-inch (M4)"`) ve başka bir iOS çalışma zamanı için `--runtime "iOS 27.2"` parametresini iletin. `--preview <id-or-link>`, simülatör başlatıldıktan sonra bir Önizlemeyi yükler ve başlatır; `--open` ise onu Mac'inizde bir pencerede gösterir.

Diğer tüm komutlar, simülatörün kimliğini ilk bağımsız değişken olarak alır. Bunu atlamak için `TUIST_SIMULATOR_ID` değişkenini ayarlayın:

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### API'den {#create-api}

`POST /api/accounts/{account_handle}/sandboxes/simulators` ile sandbox yazma erişimine sahip bir hesap token'ı kullanarak bir simülatör oluşturun. Gövde `platform` (`ios` veya `android`), `device`, `runtime` (yalnızca iOS) ve `wait_seconds` alır. Diğer simülatör uç noktaları `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}` altındadır; [API referansı](https://tuist.dev/api/docs) bunları **Sandbox simülatörleri**.

`wait_seconds` olmadan, istek simülatör hazır olana kadar bekler; bu da ana makineler meşgul olduğunda dakikalar sürebilir. Bu parametre ile, o zamana kadar hazır olmayan bir simülatöre `creating` durumuyla yanıt verilir ve önyüklenmeye devam eder. `ready` olana kadar veya bir `error_code` ve `error_message` ile `failed` olana kadar simülatörleri `GET .../sandboxes/simulators` ile listeleyin..

### MCP üzerinden bir ajan aracılığıyla {#create-mcp}

<.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP sunucusuna</.localized_link> bağlı ajanlar, `create_simulator` ile bir simülatör oluşturur ve `sandbox_id`, `session` ve `device_id` değerlerini geri alır. `send_sandbox_device_input` gibi sandbox cihaz araçlarıyla simülatörü yönetirler, `get_sandbox_device_ui` ve `get_sandbox_screenshot`; bu üç değeri geçirerek. `list_simulators` ve `delete_simulator` bunları listeler ve siler.

## Uygulamanızı yükleyin {#install}

Bir simülatör, uygulamayı iki kaynaktan birinden çalıştırır:

- **Bir Preview** okuma izniniz olan hesaptaki projelerden birinin Preview'ı. Bir iOS simülatörü, `-sdk iphonesimulator` ile derlenen simülatör derlemesini, bir Android emülatörü ise APK'sını yükler. Bir tane paylaşmak için <.localized_link href="/guides/features/previews">Previews</.localized_link> sayfasına bakın.
- **Makinenizdeki bir uygulama**: bir simülatör `.app` dosyası (veya onu içeren bir `.zip`) ya da bir `.apk`. CLI bunu yükler, bu nedenle Tuist makinenizdeki bir yolu asla okumaz.

Bir tane yüklemek için:

- **Dashboard**: tıklayın **Preview'ı başlat** simülatör sayfasında, ardından projeyi ve Preview'ı seçin.
- **CLI**: `tuist simulator install --preview <id-or-link> --launch` veya `tuist simulator install MyApp.app --launch`.
- **API**: `preview_id` ile veya ziplenmiş uygulamayı yüklediğiniz bir `POST .../simulators/{simulator_id}/uploads` isteğinin `upload_id` değeriyle `POST .../simulators/{simulator_id}/install`. `launch: true` uygulamayı başlatır.
- **MCP**: `preview_id` ve `launch: true` ile `install_simulator_app`.

Yükleme işlemi, uygulamanın bundle tanımlayıcısını döndürür; bu tanımlayıcıyı `tuist simulator launch --app-id` ve `launch_sandbox_app` aracı tekrar başlatmak için kullanır.

## Bir simülatörü yönetin {#drive}

CLI, API ve MCP aynı işlemleri sunar. Bir girdi, bir öğeyi erişilebilirlik tanımlayıcısı veya etiketiyle bulabilir; böylece bir ajanın bir ekran görüntüsünden koordinatları hesaplamasına gerek kalmaz ve ekran değişmeyi bırakana kadar bekleyip ekranda ne olduğunu yanıtlayabilir.

| Görev | CLI (`tuist simulator …`) |
| --- | --- |
| Ekranı bir erişilebilirlik ağacı olarak okuyun | `describe-ui` veya yalnızca işlem yapılacak öğeler için `describe-ui --short` |
| Bir öğeye veya bir noktaya dokunun | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| Bir metin alanının metnini değiştirin | `fill "jane@example.com" --label Email` |
| Odaklanmış alana yazın | `type "hello"` |
| Kaydırın, sıkıştırın veya döndürün | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| Bir tuşa veya donanım düğmesine basın | `key 40` (Return), `button home` |
| Bir web sayfası veya derin bağlantı açın | `open-url myapp://settings` |
| Ekran görüntüsü alın | `screenshot -o screen.png` |
| Ekranı kaydedin | `record start`, ardından `record stop -o demo.mp4`; kayıtlar 5 dakika sonra durar |
| Uygulamanın loglarını ve çökmelerini okuyun | `logs --app-id com.example.app`, `crashes` |
| Konumu ayarlayın, push bildirimi gönderin | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| Görünümü, durum çubuğunu, panoyu ve izinleri değiştirin | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| Yüklü uygulamaları listele | `apps` |

Ekranda değişikliklerin durulmasını bekleyip yazdırmak için herhangi bir girdiye uyumak ve `describe-ui` çağırmak yerine `--then-describe-ui` ekleyin. Her komut ve seçenek için `tuist simulator --help` çalıştırın. <.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP araç listesi</.localized_link> eşleşen araçları içerir.

## Bir simülatörü canlı izleyin {#view}

Her simülatörün panoda bir sayfası vardır, **Simülatörler** hesabınızın kenar çubuğunda bulunur. Cihazı tarayıcıda yayınlar ve fare ile klavyenizle kullanırsınız. Cihazın yanında, **Etkinlik** zaman çizelgesi aracıların ve kişilerin cihazda ne yaptığını, kimin yaptığını ve ne zaman yaptığını gösterir. Sayfa ayrıca **Preview'ı başlat**, uygulamanın canlı **Loglar**, tam ekran ve **Simülatörü sil**.

- **CLI**: `tuist simulator open` simülatörü Mac'inizde bir pencerede gösterir. Tıklamalar dokunma olarak algılanır, Option tuşu ikinci bir parmak ekler ve Cmd+V Mac'inizin panosunu yapıştırır.
- **API ve MCP**: `POST .../simulators/{simulator_id}/view` ve `open_simulator_view`, kendi programınız için ekranı yayınlayan bir WebSocket URL'si ve simülatörün sayfası olan `dashboard_url` döndürür. Bir aracı, bu bağlantıyı Tuist'e giriş yapmış bir kişiye verebilir.

Bir simülatörü izlemek onu kullanmak sayılır, bu nedenle biri izlerken silinmez. Bir izleme, son izleyici ayrıldıktan 5 dakika sonra durur.

## Simülatörün yaşam süresi {#lifetime}

- **Bir simülatör, 10 dakika kullanılmazsa silinir.** Üzerinde yapılan herhangi bir işlem, bir kurulum veya birinin onu izlemesi kullanım sayılır. İşiniz bittiğinde, ücretlendirilmeyi durdurmak için onu kendiniz silin.
- **Bir iOS simülatörünün Mac'i en fazla bir gün yaşar.** Bu gün sona erdiğinde, Mac ve üzerindeki tüm simülatörler, kullanımda olanlar dahil silinir. Mac ayrıca üzerindeki son simülatörle birlikte silinir ve bir sonraki iOS simülatörünüz yeni bir Mac alır.
- **Bir Android emülatörü, başlatıldıktan 6 saat sonra durur.** Hazırda bekleyen bir emülatör, siz almadan önce bir saate kadar önceden başlatılmış olabilir, bu yüzden en az 5 saat kullanım bekleyebilirsiniz. Bundan sonra yenisini oluşturun.
- **Başarısız olan bir oluşturma 5 dakika boyunca saklanır** `error_code` ve `error_message` değerleriyle birlikte saklanır, ardından silinir. 5 dakika sonra hala başlatılmakta olan bir simülatör başarısız olur.

Bir simülatörün uygulamaları ve verileri yalnızca o simülatörde bulunur. Silindiğinde hiçbir şey saklanmaz.

## Limitler {#limits}

- **Ücretsiz hesaplar aynı anda en fazla 4 iOS simülatörü, Pro veya Enterprise hesapları ise en fazla 8 simülatör çalıştırabilir.** Bir simülatör, oluşturulduğu andan silindiği ana kadar, başlatma süreci de dahil olmak üzere kotadan düşer. Limiti aşan bir oluşturma işlemi anında HTTP 429 durumu ve `simulator_limit` koduyla başarısız olur. Yeniden denemek işe yaramaz: Artık ihtiyaç duymadığınız bir simülatörü silin veya kullanılmayan bir simülatörün silinmesini bekleyin ve ardından yeniden oluşturun. Limiti artırmak için hesabınızı yükseltin veya contact@tuist.dev adresine e-posta gönderin.
- **iOS simülatörlerinin kendine özgü bir limiti vardır.** iOS simülatörlerinin Mac'leri hesabınızın macOS sandbox limitine dahil edilmez. Her Android emülatörü kendi Linux makinesinde çalışır ve bu makine hesabınızın Linux sandbox limitinden düşer; bu nedenle limite ulaşıldığında bir Android oluşturma işlemi `account_limit` veya `member_limit` hatası alır. <.localized_link href="/guides/features/sandboxes#member-limit">sandbox limitleri</.localized_link> sayfasına bakın..
- **Tuist'in simülatör ana makineleri tüm hesaplar tarafından paylaşılır.** Bir oluşturma işleminin ihtiyaç duyduğu yeni Mac veya Linux makinesi için yer olmadığında, işlem HTTP 503 durumu ve `fleet_busy` koduyla başarısız olur. Bir döngü içinde yeniden denemeyin: birkaç dakika sonra tekrar deneyin. Hesabınızdaki Mac'lerden birine sığan bir iOS simülatörü, söz konusu Mac hâlâ başlatılıyor olsa bile yeni bir Mac gerektirmez, bu nedenle bu şekilde reddedilmez.
- **<.localized_link href="/guides/features/sandboxes#creator-only">Sandbox erişimini yalnızca oluşturucusuyla sınırlama</.localized_link> kuralı simülatörler için de geçerlidir.** Bu özellik açıkken, bir simülatörü yalnızca onu oluşturan kişi kullanabilir, üzerine kurulum yapabilir veya izleyebilir.

## Android emülatörlerinin henüz yapamadıkları {#android}

Android emülatörleri, iOS simülatörleriyle aynı komutlar, uç noktalar ve araçlarla çalışır; ancak şu sınırlamalara sahiptir:

- **Tek cihaz ve tek Android sürümü**: Android 14 (API 34) üzerinde `pixel_7`. `--runtime` reddedilir ve diğer donanım profilleri desteklenmez.
- **Döndürme, sallama veya pinch desteklenmez** Canlı görünüm, Döndür ve Salla yerine Geri, Ana Ekran ve Uygulama Değiştirici düğmelerine sahiptir.
- **`fill` desteklenmiyor.** Metin alanına dokunun, ardından yazın.
- **Çökme listesi yoktur** Bir uygulamanın çökmeleri, o uygulama için emülatörün logcat çıktısı olan kendi günlüğünde (`tuist simulator logs`) görünür.
- **Konum, anlık bildirimler, görünüm, durum çubuğu, pano veya gizlilik ayarları desteklenmez.**
- **Yazılım tabanlı render** Emülatör GPU olmadan çizim yapar, bu nedenle animasyonlar ve oyunlar bir telefonda veya yerel bir emülatörde olduğundan daha yavaş çalışır.
- **Koordinatlar piksel cinsindendir**, iOS'taki gibi point cinsinden değil.

## Fiyatlandırma {#pricing}

Her iOS simülatörü veya Android emülatörünün maliyeti **dakikada $0.02**, açılışından silinene kadar geçerlidir. Üzerinde çalıştığı Mac veya Linux makinesi için faturalandırma yapılmaz. Bir iOS simülatör dakikası, hesabınızın ücretsiz macOS dakikalarından 0,4'ünü harcar; böylece 100 ücretsiz macOS dakikası 250 simülatör dakikasını karşılar ve bir emülatör dakikası ücretsiz Linux dakikalarını değeri oranında harcar. Hesabınızdaki Kullanım sayfası simülatörleri kendi kartında gösterir. Ücretsiz dakikalar ve planlar için <.localized_link href="/guides/features/sandboxes#pricing">sandbox fiyatlandırması</.localized_link> sayfasına bakın.

Ücretsiz plandaki bir hesap, ücretsiz dakikaları tükendiğinde bir sonraki aya kadar simülatör oluşturamaz; `allowance_exhausted` hatası alır.
