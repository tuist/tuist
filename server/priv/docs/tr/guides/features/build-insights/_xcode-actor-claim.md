## Aktör iddiasını bildir {#report-actor-claim}

Rapor oluşturma istekleri isteğe bağlı  `x-tuist-actor-id` üstbilgisini yalnızca açıkça  `TUIST_ACTOR_ID` kuruluş kapsamında bir etikete ayarladığınızda, örneğin  `TUIST_ACTOR_ID=employee-123 tuist inspect build`. Varsayılan olarak hiçbir etiket gönderilmez ve Tuist işletim sistemi kullanıcı adlarını algılamaz. Boş bir  `TUIST_ACTOR_ID` bildirilen tanımlayıcıyı atlar ancak kimlik bilgilerine dayalı doğrulanmış kimliği kaldırmaz. Tanımlayıcılar boşluk içermeyen yazdırılabilir ASCII karakterlerinden oluşan 1-128 bayt olmalıdır; geçersiz geçersiz kılmalar geri dönüş yapılmadan atlanır. Özel bir proxy tanımadığı üstbilgileri reddederse, boş ortam değişkeni geçersiz kılarak bu özellikten çıkabilirsiniz.

Doğrulanmış bireysel kimlik bilgileri önceliklidir; aksi takdirde istemci tarafından bildirilen tanımlayıcılar  **Doğrulanmamış** olarak gösterilir ve hiçbir zaman izin vermez veya kullanıcılara otomatik olarak bağlanmaz. Tanımlayıcılar, proje herkese açık olduğunda herkese açık görüntüleyiciler de dahil olmak üzere projenin raporlarını görüntüleyebilen herkes tarafından görülebilir ve veri dışa aktarımlarına dahil edilir; bu nedenle gizli bilgileri dahil etmeyin. Bu, derleme, test ve komut olayı raporları için geçerlidir. Eski sunucular isteğe bağlı üstbilgiyi yok sayar ve yeni sunucular bunu içermeyen eski istemcileri kabul eder. Tanımlayıcısı olmayan yeni paylaşılan belirteç raporları  **Bilinmiyor**, gösterir, yayımlayan kuruluş yerine; geçmiş raporlar önceki atıflarını korur. Derleme ve test listeleri doğrulanmış kullanıcıları doğrulanmamış bildirilen tanımlayıcılardan ayırır. Kendi kendine barındırılan örnek kimlik bilgisi gerektirmeyen raporlamayı açıkça etkinleştirmediği ve istemci bu politikayı keşfetmediği sürece kimlik doğrulama gerekli olmaya devam eder.

### Şema işlem sonu eylemleri {#actor-claim-post-actions}

Aktör iddiaları varsayılan olarak devre dışıdır. Bir şema işlem sonu eylemi için yapılandırmak üzere  `TUIST_ACTOR_ID` o betiğe yazın, kabuk dışa aktarımlarına güvenmek yerine. Dock'tan başlatılan Xcode,  `~/.zshrc`. Homebrew ile yapılandırılmış bir iddiayı açıkça bastırmak için şunu kullanın:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export TUIST_ACTOR_ID=""
tuist inspect build
```

Mise ile, Mise ortamını yükledikten sonra değeri geçersiz kılın:

```sh
$HOME/.local/bin/mise x -C "$SRCROOT" -- env TUIST_ACTOR_ID="" tuist inspect build
```

Dahil olmak için boş değer yerine açık bir etiket kullanın.
