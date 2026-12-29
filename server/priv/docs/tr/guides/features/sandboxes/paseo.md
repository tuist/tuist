---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Paseo'da Linux ve macOS çalışma alanlarını açın, Codex'i çalıştırın ve bir Tuist sandbox'ında iOS Simülatörü ile etkileşime geçin."
}
---
# Paseo {#paseo}

Tuist eklentisi, uzak çalışma alanlarını [Paseo'ya](https://paseo.sh) ekler. Bir kabuk, Git ve Codex için Linux'u veya Xcode ile Apple uygulamalarını derleyip test etmek için macOS'i seçin. Her <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, Paseo'da bağlı bir ana bilgisayar olarak görünür.

## Tuist hesabınızı bağlayın {#connect}

Paseo arka plan programınızı çalıştıran makinede Paseo 0.23 veya üstü, Node.js 24 ve npm kullanın. Tuist CLI ile oturum açın ve işlem ücretlerini ödeyecek hesabı belirlemek için `TUIST_ACCOUNT_HANDLE` değişkenini ayarlayın. Örneğin, bağımsız bir arka plan programı başlatmak için:

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

Arka plan programınız zaten bir hizmet olarak çalışıyorsa, ortamında `TUIST_ACCOUNT_HANDLE` değişkenini ayarlayın ve yeniden başlatın. CLI oturumu yerine, arka plan programına `account:sandboxes:write` yetkisine sahip bir `TUIST_TOKEN` verebilirsiniz. Yalnızca güvenilir bir arka plan programı kullanın. Onu yönetebilen kişiler sandbox'larınızı da çalıştırabilir.

## Eklentiyi yükleyin {#install}

Eklentileri şurada etkinleştirin **Ayarlar → Eklentiler**. Arka plan programı makinesinde ikinci bir terminalde şunu çalıştırın:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Paseo'da eklentiye izin verin. Açın **Tuist Sandbox'ları** kenar çubuğunda ve seçin **Oluştur** Linux veya macOS'un yanında. Eklenti, sandbox'a npm'den Paseo ve Codex'i yükler ve onu Paseo'nun şifreli geçişi üzerinden bağlar. Her iki makinenin de geçişe giden erişime ihtiyacı vardır.

## Oturum başlatın {#session}

Sandbox,  **Çevrimiçi**,  gösterdiğinde seçin **Çalışma alanını aç**. Çalışma alanı boş olarak başlar. Terminalinde deponuzu klonlayın ve Codex'te oturum açın:

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

Paseo'da bir sohbet başlatın ve Codex'ten testlerinizi çalıştırmasını isteyin. Dosyalar, aracı geçmişi ve sağlayıcı kimlik bilgileri sandbox'ta bulunur. Eklenti, yerel kopyanızı kopyalamaz veya yerel model kimlik bilgilerinizi iletmez.

## iOS Simülatörünü kullanın {#simulator}

Seçin **Simülatör** macOS satırında. Eklenti, çalışan bir iPhone'u yeniden kullanır veya bir tane başlatır, ardından npm'den `serve-sim`'i başlatır. Çalışma alanından uygulamanızı o cihazda çalıştırın. Paseo'nun masaüstü tarayıcı panelinde veya harici tarayıcınızda önizlemeye dokunabilir ve yazabilirsiniz. Önizleme URL'si erişim kimlik bilgilerini içerdiğinden onu gizli tutun.

## İşlem ücretlerini durdurun {#pause}

Her Paseo arka plan programında hesap başına bir Linux ve bir macOS sandbox'ı tutabilirsiniz. Oturumlar, Paseo'yu kapatsanız bile altı saate kadar çalışır. Herhangi bir simülatör önizlemesini kapatın ve **Duraklat** seçerek işlem ücretlerini durdurun. **Devam ettir** dosyalarınızı saklar, ancak arşivlemeden sonra işlemleri yeniden başlatmanız gerekebilir.

Şunu seçin: **Sil** sandbox'ı, dosyalarını ve aracı geçmişini kalıcı olarak kaldırmak için. Eklentiyi kaldırmak, sandbox'larınızı Tuist'te bırakır.
