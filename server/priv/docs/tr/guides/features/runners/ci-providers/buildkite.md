---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CI sağlayıcıları · Runner'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Runner'larında ilk Buildkite işinizi çalıştırın: kümenizi bağlayın, bir Tuist profili adına bir kuyruk adlandırın ve bir adımdan hedefleyin."
}
---
# Buildkite {#buildkite}

Tuist, Buildkite kümenizdeki kendi barındırdığınız kuyrukları izler ve orada bulduğu işleri filoda çalıştırır. Pipeline'larınız Buildkite üzerinde çalışmaya devam eder; yalnızca işlem gücü değişir. Filoda bir iş çalıştırmak üç değişiklik gerektirir: kümenizi bağlayın, bir Tuist <.localized_link href="/guides/features/runners/profiles">profili</.localized_link> adına bir kuyruk adlandırın ve bir adımdan hedefleyin.

1. **Kümenizi bağlayın.** Buildkite'ta kümenizi açın, şuraya gidin **Agent Token'ları**, ve bir token oluşturun; `bkct_` ile başlar. Tuist kontrol panelinizde şuraya gidin **Ayarlar → Entegrasyonlar**, seçin **Bağla** Buildkite kartında seçin, kuruluş slug'ınızı ve token'ınızı girin. Token şifreli olarak saklanır ve bir daha gösterilmez. Kuruluşu değiştirmek veya token'ı daha sonra döndürmek için karttaki alanları düzenleyin ve şunu seçin **Değişiklikleri kaydet**. Tuist, kümeyi bir dakika içinde izlemeye başlar.
2. **Bir Tuist profili adına bir kuyruk adlandırın.** Her etkin hesap, kullanıma hazır iki <.localized_link href="/guides/features/runners/profiles">profille</.localized_link>, `linux` ve `macos` ile başlar ve bir iş, kuyruk anahtarı bir profilin etiketiyle eşleştiğinde alınır. Kümenizde `tuist-linux` ve `tuist-macos` anahtarlı kendi barındırdığınız kuyruklar oluşturun, ardından bir adımdan birini hedefleyin:

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **Push edin ve izleyin.** İş kuyruğa alınır, bir runner tarafından üstlenilir ve **Runner'lar** Tuist kontrol panelinizin bölümüne geri aktarılır; burada günlüklerini, adımlarını ve makine metriklerini takip edebilirsiniz. Runner, günlüğü işin içinden, yalnızca o işe özel bir kimlik bilgisiyle gönderir, bu nedenle herhangi bir Buildkite API token'ına gerek yoktur.

## Duraklatma ve bağlantıyı kesme {#pausing-and-disconnecting}

Bir Buildkite kuyruğunda dağıtımı duraklatmak, Tuist'in oradan yeni iş almasını engeller. Halihazırda çalışmakta olan işler etkilenmez.

altındaki Buildkite kartında kümenin bağlantısını kesmek **Ayarlar → Entegrasyonlar** Tuist'in onu tamamen izlemesini durdurur.

## Önbellek birimleri {#cache-volumes}

Xcode, modül ve Gradle önbelleklerini ve diğer dizinleri işler arasında <.localized_link href="/guides/features/runners/cache-volumes">önbellek birimleriyle</.localized_link> koruyun. Bunları checkout işleminden sonra ve bunları kullanan komutlardan önce ekleyin.
