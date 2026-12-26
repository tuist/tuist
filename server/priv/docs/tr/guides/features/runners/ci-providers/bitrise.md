---
{
  "title": "Bitrise",
  "titleTemplate": ":title · CI sağlayıcıları · Runner'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Bitrise derlemelerinizi Tuist Runner'larında çalıştırın: çalışma alanınızı bağlayın, kendi barındırdığınız bir runner havuzunu bir Tuist profiliyle eşleştirin ve iş akışınızda havuzu seçin."
}
---
# Bitrise {#bitrise}

> [!WARNING]
> **Yalnızca özel depolar**
>
> Tuist, her Bitrise derlemesine güvenir: derlemeler hesabınızın önbelleğini paylaşır ve bu önbelleğe yazabilir. İş akışları genel bir deponun çatallarından gelen çekme isteklerini derleyen bir havuzu eşleştirmeyin.

Tuist, Bitrise çalışma alanınızın kendi barındırdığı runner havuzlarını sunar. Bu havuzlardan birini seçen bir derleme, havuzla eşleştirdiğiniz <.localized_link href="/guides/features/runners/profiles">profilin</.localized_link> Tuist makinesinde çalışır. İş akışlarınız, tetikleyicileriniz ve günlükleriniz Bitrise'ta kalır; yalnızca makineler değişir.

1. **Çalışma alanınızı bağlayın.** Bitrise'ta açın: **Workspace settings → Security → Workspace API tokens** ve şuna sahip bir belirteç oluşturun: **Viewer** çalışma alanı rolüne ve **Tester/QA** tüm projeler için Bitrise CI erişimine sahip olun. Tuist kontrol panelinizde şuraya gidin: **Settings → Integrations**, seçin **Connect** Bitrise kartında seçin ve belirteci yapıştırın. Tuist, çalışma alanını belirteçten okur, belirteci şifrelenmiş olarak saklar ve bir daha göstermez.
2. **Bir runner havuzu oluşturun.** Bitrise'ta açın: **Workspace settings → Infrastructure**, seçin **Add Runner pool**, ve temsil ettiği makinenin adını verin, örneğin `tuist-macos`. Havuz belirtecini kopyalayın: Bitrise bunu yalnızca bir kez gösterir.
3. **Havuzu bir Tuist profiliyle eşleştirin.** Tuist'teki Bitrise kartında **Runner pools**, altında havuzu, derlemelerinin çalışması gereken Tuist profilini seçin, havuz belirtecini yapıştırın ve **Add pool**. Her etkin hesap iki profille başlar: `tuist-linux` ve `tuist-macos`. Kullanmak istediğiniz her profil için bir havuz ekleyin.
4. **İş akışınızda havuzu seçin.** Bitrise'ın Workflow Editor'ünde açın: **Stacks & Machines** ve seçin: **Self-Hosted Runner: tuist-macos**. `bitrise.yml` dosyasında, Tuist'in havuz adının altında gösterdiği havuzun yığınını ayarlayın:

   ```yaml
   meta:
     bitrise.io:
       stack: agent-pool-a0c641c0-142f-427d-a326-07f0f6c2a1be
   ```

5. **Bir derleme çalıştırın.** Birkaç saniye içinde bir Tuist makinesi havuza bağlanır, derlemeyi üstlenir ve tamamlandığında bağlantısı kesilir. Derleme, Tuist kontrol panelinizin **Runners** bölümünde, makine metrikleri ve günlüklerinin bulunduğu Bitrise'a geri dönen bir bağlantı ile birlikte görünür.

## Adanmış havuzlar {#dedicated-pools}

Tuist ile eşleştirdiğiniz havuzları yalnızca Tuist için kullanın. Kendi makinelerinizden biri de eşleştirilmiş bir havuza bağlanırsa, o havuzdaki derlemeler için Tuist ile rekabet eder.

## Runner sınırı {#runner-limit}

Her Tuist makinesi, bir derleme çalıştırdığı sürece bir Bitrise runner'ı olarak sayılır ve bağlantısı kesildiğinde sayıma dahil olmaz. Bu nedenle, Bitrise planınızın runner sınırı, Tuist eş zamanlılık sınırınıza ek olarak, aynı anda Tuist üzerinde çalışabilecek derleme sayısını sınırlar.

## Bağlantıyı kesme {#disconnecting}

Bitrise kartından bir havuzu kaldırmak, Tuist'in o havuzun derlemelerini almasını engeller. Halihazırda çalışan derlemeler etkilenmez.

Seçim **Bağlantıyı kes** Bitrise kartında, çalışma alanını ve tüm havuzlarını kaldırır.
