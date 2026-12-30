---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxlar · Özellikler · Kılavuzlar · Tuist",
  "description": "Paseo'da Linux ve macOS çalışma alanlarını açın, kodlama ajanlarını çalıştırın ve uygulamanızı canlı bir simülatörde deneyin."
}
---
# Paseo {#paseo}

Tuist eklentisi, uzak çalışma alanlarını [Paseo](https://paseo.sh) ekler. Bir kabuk, Git ve Codex için Linux'u veya Xcode ile Apple uygulamalarını derleyip test etmek için macOS'i seçin. Her <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>, Paseo'da bağlı bir ana bilgisayar olarak görünür.

## Tuist hesabınızı bağlayın {#connect}

Paseo 0.23 veya daha yeni bir sürümü, Node.js 24 ve npm kullanın. Paseo daemon'unu çalıştıran makinede `tuist auth login` komutuyla oturum açın. Yalnızca güvenilir bir daemon kullanın. Onu yönetebilen kişiler sandbox'larınızı da yönetebilir.

## Eklentiyi yükleyin {#install}

Eklentileri şurada etkinleştirin **Ayarlar → Eklentiler**. Daemon makinesinde şunu çalıştırın:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Paseo'da eklentiye izin verin ve **Tuist Sandbox'ları** kenar çubuğunda açın. Altında **Faturalandırma kuruluşu**, kişisel hesabınızı veya bir kuruluşu seçin. Yalnızca bir seçeneğiniz varsa, Paseo bunu otomatik olarak seçer. Paseo seçiminizi bu cihazda hatırlar.

Seçin **Oluştur** Linux veya macOS'un yanında. Eklenti, sandbox'a npm'den Paseo ve Codex'i yükler ve onu Paseo'nun şifreli geçişi üzerinden bağlar. Her iki makinenin de geçişe giden erişime ihtiyacı vardır.

![Linux ve macOS'un çevrimiçi olduğu, kenar çubuğunda her ana bilgisayar için bir çalışma alanı bulunan Paseo görünümü](/marketing/images/changelog/2026.12.29-paseo.webp)

## Oturum başlatın {#session}

Sandbox,  **Çevrimiçi**, klasör simgesini seçin (**Çalışma alanını aç**). Terminal ve ajanlar sandbox'ta çalışır. Her yeni çalışma alanı, yerel kopyanız veya kimlik bilgileriniz olmadan boş olarak başlar. Dosyalarınız ve ajan geçmişiniz oturumlar arasında orada kalır.

## Simülatör {#simulator}

telefon simgesini seçin (**Simülatör**) macOS'un yanında bulunan. Paseo, çalışan simülatörün canlı bir önizlemesini açar veya sizin için bir tane başlatır. Ajanınızdan uygulamanızı bu cihazda derlemesini ve çalıştırmasını isteyin.

![Cihaz listesinde akışı yapılan cihaz seçiliyken canlı iPhone önizlemesi](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

Paseo'nun masaüstü tarayıcı panelinde veya harici tarayıcınızda önizlemeye dokunabilir ve yazabilirsiniz. Önizleme URL'si erişim kimlik bilgilerini içerdiğinden onu gizli tutun.

## İşlem ücretlerini durdurun {#pause}

Her Paseo arka plan programında hesap başına bir Linux ve bir macOS sandbox'ı tutabilirsiniz. Oturumlar, Paseo'yu kapatsanız bile altı saate kadar çalışır. Herhangi bir simülatör önizlemesini kapatın ve **Duraklat** seçerek işlem ücretlerini durdurun. **Devam ettir** dosyalarınızı saklar, ancak arşivlemeden sonra işlemleri yeniden başlatmanız gerekebilir.

Seçin **Sil** sandbox'ı, dosyalarını ve aracı geçmişini kalıcı olarak kaldırmak için. Eklentiyi kaldırmak, sandbox'larınızı Tuist'te bırakır.
