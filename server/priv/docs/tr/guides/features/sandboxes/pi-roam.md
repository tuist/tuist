---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "Pi Roam oturumlarının Xcode ile uygulama derleyip test edebilmesi için Tuist Mac ve Linux sandbox'larını Pi Roam'e ekleyin."
}
---
# Pi Roam {#pi-roam}

Bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox'ını</.localized_link> Pi Roam'e makine olarak ekleyin ve herhangi bir oturumdan içinde çalışın: Xcode ile Mac'te veya Linux'ta. Pi dosyaları orada düzenler ve komutları çalıştırır; siz de konuşmanın yanında aynı makinenin dosyalarını ve terminallerini açabilirsiniz.

## Gereksinimler {#requirements}

- Kendinize ait bir Pi'de Pi Roam 1.11 veya üstü. Yalnızca sahipler eklenti yükleyebilir ve sandbox ekleyebilir.
- Bir Tuist hesabı.

## Eklentiyi yükleyin {#install}

1. Pi Roam'de açın **Ayarlar → Eklentiler** ve **Eklenti ekle**.
2. `npm:@tuist/pi-sandbox` girin ve **Ara**.
3. Tıklayın **Yükle**.

## Sandbox ekle {#add}

1. Ayarlar'da **Ayarlar**, tıklayın **Yeni**, sonra **Makineler**, ve seçin **Tuist sandbox**.
2. Tıklayın **Tuist ile giriş yap**. Tuist yeni bir sekmede açılır. Pi Roam ile aynı kodu gösterdiğinden emin olun ve onaylayın.
3. Pi Roam'e geri döndüğünüzde macOS veya Linux'u ve kullanılacak Tuist hesabını seçin. macOS'te bir Xcode sürümü de girebilirsiniz.
4. Tıklayın **Oluştur**. Linux sandbox'ı birkaç saniye, Mac sandbox'ı ise bir dakikaya kadar sürebilir.

Yalnızca bir kez giriş yaparsınız. Ekleyeceğiniz bir sonraki sandbox 3. adımdan başlar.

## Sandbox'ta çalışın {#work}

Bir oturum açın ve ilk mesajınızı gönderin. Ardından mesaj kutusunun altında beliren bilgisayar simgesine tıklayın ve bir **Tuist sandbox** klasör seçin. Pi'den `xcodebuild -version` veya Linux'ta `uname -a` komutunu çalıştırmasını isteyin.

Sandbox kodunuz olmadan başlar, bu nedenle önce Pi'den deponuzu klonlamasını isteyin. Komutları kendiniz çalıştırmak için **+** oturumun üst kısmındaki **Terminaller**.

## Duraklatma ve silme {#pausing}

Bir sandbox, son kullanımınızdan yaklaşık iki saat sonra duraklatılır. Dosyaları korunur, ancak çalışan komutlar durur. Duraklatılmış durumdayken ücretsizdir ve siz veya Pi bir sonraki kullandığınızda tekrar başlar. Açık bıraktığınız bir sekme veya terminal onu çalışır durumda tutmaz, ancak oturumlarından birini açmak onu tekrar başlatabilir.

Bir sandbox'ı ve dosyalarını silmek için **Ayarlar** ve **Sil**.
