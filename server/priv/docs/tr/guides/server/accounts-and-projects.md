---
{
  "title": "Hesaplar ve projeler",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Tuist'te hesapların ve projelerin nasıl oluşturulacağını ve yönetileceğini öğrenin."
}
---
# Hesaplar ve projeler {#accounts-and-projects}

Bazı Tuist özellikleri, veri kalıcılığı sağlayan ve diğer hizmetlerle etkileşime girebilen bir sunucu gerektirir. Sunucuyla etkileşime geçmek için yerel projenize bağladığınız bir hesaba ve bir projeye ihtiyacınız vardır.

## Hesaplar {#accounts}

Sunucuyu kullanmak için bir hesaba ihtiyacınız var. Kaydolduğunuzda ilk organizasyonunuzla birlikte bir hesap oluşturulur, böylece projeleriniz için hemen bir alanınız olur. Hesap adı, kimlik sağlayıcısından (örn. GitHub) veya e-posta adresinizin ilk kısmından gelir ve aynı zamanda kullanıcı adınızdır.

Organizasyonlar projelerin sahibidir ve diğer üyeleri iş birliği için davet etmenize olanak tanır. Bir *tanıtıcı* URL'ler oluşturulurken kullanılır. Şirketiniz için bir tane gibi daha fazlasını oluşturabilir ve ilkinin **Ayarlar** artık ihtiyaç duymadığınızda. Silmek, projelerini siler ve oturum açma bilgilerinizi ve kullanıcı adınızı korur, böylece bu adı başka bir organizasyon için kullanamazsınız.

Organizasyonu <.localized_link href="/cli/organization">`tuist organization`</.localized_link> altındaki alt komutlarla yönetebilirsiniz. Yeni bir organizasyon oluşturmak için şu komutu çalıştırın:
```bash
tuist organization create {account-handle}
```

### Kuruluş üyeliği {#organization-membership}

Kullanıcılar bir davet, otomatik tek oturum açma kaydı veya <.localized_link href="/guides/integrations/authentication/scim">Etki Alanı Arası Kimlik Yönetim Sistemi sağlama</.localized_link> aracılığıyla kuruluş üyesi olabilirler..

Kuruluşun kimlik sağlayıcısıyla kimlik doğrulama yapmak tek başına üyelik sağlamaz. Kuruluşun <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">tek oturum açma kayıt politikası</.localized_link>, güvenilir etki alanından gelen bir kullanıcının davete ihtiyaç duyup duymadığını veya otomatik olarak katılıp katılamayacağını belirler.

Yöneticiler, panelden veya <.localized_link href="/cli/organization/invite">`tuist organization invite`</.localized_link> ile bir üyeyi davet edebilir. Davet edilen kişi kabul ettiğinde ona `user` rolü dışında bir rol vermek için `--role admin` veya `--role viewer` parametresini belirtin. Bir davet, yalnızca daveti gönderen kişi o roldeki kişileri davet etme yetkisine sahip olduğu sürece geçerlidir. Eğer rolü değişirse, başka bir yönetici daveti şuradan yeniden gönderebilir **Üyeler**. Bir üyeyi kaldırmak, gönderdiği davetleri de siler.

### Roller {#roles}

Her kuruluş üyesi üç rolden birine sahiptir:

| Rol | Sağladıkları |
| --- | --- |
| **Yönetici** | Bir kullanıcının yapabileceği her şey artı kuruluşu yönetme: üyeler ve davetler, projeler, faturalandırma, belirteçler, web kancaları ve ayarlar. |
| **Kullanıcı** | Kuruluşun çalışmalarını okur ve üzerinde işlem yapar: derlemeleri ve testleri çalıştırma, önbelleğe yazma, önizlemeler oluşturma ve silme ve bir test senaryosunun durumunu değiştirme. |
| **Görüntüleyici** | Kuruluşun çalışmalarını okur ve hiçbirinde değişiklik yapmaz. Panolar, derlemeler, test çalıştırmaları, kararsız ve karantinaya alınmış testler, önizlemeler, paketler ve runner etkinliklerinin tümü okunabilirdir. Bir runner'a etkileşimli kabuk veya VNC oturumu bağlamak bu yetki kapsamında değildir, çünkü makinede komut çalıştırılmasını sağlar. Bir çalıştırmanın oturum arşivini indirmek de bu yetki kapsamında değildir, çünkü günlükleri kimlik bilgileri içerebilir. |

Birini davet ederken bir rol seçin ve daha sonra **Üyeler** bölümünden değiştirin. Bu şekilde ayarlanan bir rol, sonraki oturum açmalarda asla değiştirilmez.

### Denetim günlüğü {#audit-log}

**Ayarlar > Denetim günlüğü** hesabın kasalarında, webhook'larında, iş yükü güven politikalarında, imajlarda ve Amp çalışma alanı bağlantılarında kimin değişiklik yaptığını en yeniden eskiye doğru listeler. Etkinliğe veya kaynağa göre filtreleyebilirsiniz. Kasa ve sır yapılan değişiklikler hiçbir zaman bir sırrın değerini içermez. Bir sırrı alan işler, kasanın kendi <.localized_link href="/guides/features/remote-builds#secrets">etkinlik günlüğünde</.localized_link> bulunur..

Yöneticiler denetim günlüğünü okuyabilir. Kullanıcıların da okuyabilmesine izin vermek için **Denetim günlüğünü görüntüle** içindeki **Üyeler > Kullanıcı izinleri**.

Ayrıca terminalden de okuyabilirsiniz:

```bash
tuist account audit-log {account-handle}
tuist account audit-log {account-handle} --resource-type vault_secret --action deleted
tuist account audit-log {account-handle} --json
```

Bir betikten toplamak için, örneğin kendi günlüğünüze kopyalamak üzere, tüm projelere erişimi olan ve `account:audit_log:read` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteciyle</.localized_link> `GET /api/accounts/{account_handle}/audit-log` çağrısı yapın. Bir sonraki sayfayı okumak için yanıtın `next_cursor` değerini `after` olarak iletin.

## Projeler {#projects}

Projelerinizin bir uzak proje aracılığıyla hesabınızla bütünleştirilmesi gerekir. GitHub karşılaştırmasına devam edersek, bu durum değişikliklerinizi gönderdiğiniz yerel ve uzak bir depoya sahip olmak gibidir. Projeleri oluşturmak ve yönetmek için <.localized_link href="/cli/project">`tuist project`</.localized_link> komutunu kullanabilirsiniz.

Projeler, kuruluş tanıtıcısı ve proje tanıtıcısının birleştirilmesiyle elde edilen tam bir tanıtıcı ile tanımlanır. Örneğin, `tuist` tanıtıcısına sahip bir kuruluşunuz ve `tuist` tanıtıcısına sahip bir projeniz varsa, tam tanıtıcı `tuist/tuist` olur..

Yerel ve uzak proje arasındaki bağlama, yapılandırma dosyası aracılığıyla yapılır. Eğer bir yapılandırma dosyanız yoksa, `Tuist.swift` dosyasını oluşturun ve aşağıdaki içeriği ekleyin:

```swift
let tuist = Tuist(fullHandle: "{account-handle}/{project-handle}") // e.g. tuist/tuist
```

> [!WARNING]
> **Yalnızca Tuist projesine özgü özellikler**
>
> Bazı <.localized_link href="/guides/features/cache/module-cache">modül önbelleğe alma</.localized_link> gibi özelliklerin Tuist tarafından yönetilen bir proje gerektirdiğini unutmayın. Projenizi yönetmek için Tuist kullanmıyorsanız, bu özellikleri kullanamazsınız.


Projenizin URL'si tam tanıtıcı kullanılarak oluşturulur. Örneğin, genel olan Tuist panosuna şu adresten erişilebilir: [tuist.dev/tuist/tuist](https://tuist.dev/tuist/tuist), burada `tuist/tuist` projenin tam tanıtıcısıdır.
