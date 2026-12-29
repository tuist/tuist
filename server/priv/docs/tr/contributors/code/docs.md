---
{
  "title": "Dokümanlar",
  "titleTemplate": ":title · Kod · Katkıda Bulunanlar · Tuist",
  "description": "Tuist dokümantasyon sitesine katkıda bulunun."
}
---
# Dokümanlar {#docs}

Kaynak: [github.com/tuist/tuist/tree/main/server/priv/docs](https://github.com/tuist/tuist/tree/main/server/priv/docs)

## Ne işe yarar {#what-it-is-for}

Docs sitesi, Tuist'in ürün ve katkıda bulunan dokümantasyonunu barındırır. Tuist sunucusunun bir parçasıdır; altındaki Markdown sayfalarını işleyen bir Phoenix uygulamasıdır `server/priv/docs/en` şurada `/docs`.

## Nasıl katkıda bulunulur {#how-to-contribute}

Altındaki İngilizce sayfaları düzenleyin `server/priv/docs/en`. Çeviriler ayrı olarak yönetilir, bu yüzden diğer yerel dizinleri düzenlemeyin. Kenar çubuğu şurada tanımlanır: `server/lib/tuist/docs_sidebar.ex`; okuyucuların bulabilmesi için yeni sayfaları oraya ekleyin.

Birden çok sayfa aynı metni paylaştığında, örneğin derleme sistemleri arasında aynı bölümü, adı şununla başlayan bir dosyaya koyun: `_` bu sayfaların yanına yerleştirin ve bir `@snippet:` dosyaya işaret eden HTML yorumuyla ekleyin, tıpkı kararsız testler sayfalarında olduğu gibi. Şununla başlayan dosyalar `_` kendi başlarına sayfa olarak yayınlanmaz.

### Sunucuyu  {#set-up-locally}

Sunucuyu `server` dizininden, kendi [. Ardından ](https://github.com/tuist/tuist/blob/main/server/AGENTS.md):

```bash
cd server
mise install
mise run dev
```

Ardından [http://localhost:8080/en/docs](http://localhost:8080/en/docs).

### CLI referansı, en son CLI sürümünün komut spesifikasyonundan oluşturulur, bu nedenle yerel olarak derlenmesine gerek yoktur. {#generated-content}

ProjectDescription API referansı, ayrı bir DocC sitesi olarak şu adreste barındırılır: 

ProjectDescription API referansı, şurada ayrı bir DocC sitesi olarak barındırılır: [. Yerel olarak derlemek için ](https://projectdescription.tuist.dev). Yerel olarak derlemek için `mise run docs:project-description` depo kökünden çalıştırın.
