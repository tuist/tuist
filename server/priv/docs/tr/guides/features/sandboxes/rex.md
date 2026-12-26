---
{
  "title": "Rex",
  "titleTemplate": ":title · Sandbox'lar · Özellikler · Kılavuzlar · Tuist",
  "description": "Kodlama ajanınızın yanındaki bir Rex bölmesinde Tuist Mac ve Linux sandbox'larını ve canlı bir iOS simülatörünü açın."
}
---
# Rex {#rex}

Bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link>'ını [Rex](https://www.superlogical.com/rex) terminali bölmesinde, kodlama ajanınızın yanında açın: Xcode'lu bir Mac'te kabuk, Linux'ta kabuk veya dokunup yazı yazabileceğiniz canlı bir iOS simülatörü.

## Kurulum {#install}

Rex'e, Node.js 22.19 veya daha yeni bir sürüme ve `tuist auth login` ile oturum açılmış <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>'ya ihtiyacınız var. Ardından şunu çalıştırın:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

Yükleyici; `@tuist/rex` paketini, Rex `init.lua` dosyanıza bir satır ekler ve ajanınıza bunu kullanmayı öğreten bir beceri tanımlar.

## Bölme açma {#open}

Şu tuşlara basın: <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>, ardından <.shortcut_key size="small">O</.shortcut_key> tuşlarına basın ve bir Mac, Linux makinesi veya simülatör seçin. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> ve ardından <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> veya <.shortcut_key size="small">S</.shortcut_key> doğrudan birini açar.

Simülatör bölmesinde, dokunmak için tıklayın, kaydırmak için sürükleyin, yazmak için <.shortcut_key size="small">I</.shortcut_key> tuşuna basın (<.shortcut_key size="small">Esc</.shortcut_key> durdurur), Ana Ekran için <.shortcut_key size="small">H</.shortcut_key> ve kapatmak için <.shortcut_key size="small">Q</.shortcut_key> tuşlarını kullanın. Saniyede yaklaşık dört kez yeniden çizilir.

Ajanınız aynı bölmeleri `tuist-rex open mac` ve `tuist-rex open sim` ile açabilir.

## Duraklatma {#pausing}

Bir sandbox kullanan son bölmeyi kapattığınızda, eklenti onu duraklatır ve dosyalarını saklar. Sonraki bölme onu devam ettirir. Hepsini şimdi duraklatmak için `tuist-rex pause` veya birini silmek için `tuist-rex delete <id>` komutunu çalıştırın.
