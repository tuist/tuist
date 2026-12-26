---
{
  "title": "SCIM sağlama",
  "titleTemplate": ":title | Kimlik Doğrulama | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "Okta veya Microsoft Entra ID ile SCIM sağlamanın nasıl yapılandırılacağını öğrenin."
}
---
# SCIM sağlama {#scim-provisioning}

Tuist, bir kimlik sağlayıcının kuruluş üyelerini otomatik olarak oluşturmasına, güncellemesine ve sağlamasını sonlandırmasına olanak tanıyan SCIM 2.0 sağlamayı destekler.

SCIM,  **Kimlik Doğrulama** sekmesinden yapılandırılır. SCIM belirteci, SCIM erişimiyle sınırlandırılmış, kuruluşa ait bir hesap belirtecidir ve oluşturulduğunda yalnızca bir kez gösterilir.

> [!NOTE]
> SCIM, üyeliği ve yaşam döngüsünü yönetir. <.localized_link href="/guides/integrations/authentication/sso">Tek Oturum Açma</.localized_link> işlevinin yerini almaz. Sağlanan kullanıcıların kimlik sağlayıcınız üzerinden oturum açması gerekiyorsa SSO'yu ayrı olarak yapılandırın.

Sağlanan kullanıcılar zaten kuruluş üyesidir. Aynı e-posta adresiyle oturum açtıklarında, bu üyelik sağlayıcı kimliklerini bağlamak için güven oluşturabilir. <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">doğrulanmış oturum açma e-posta etki alanı</.localized_link> ve <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">kayıt politikası</.localized_link>, henüz sağlanmamış veya kuruluşa eklenmemiş kullanıcıları yönetir.

## Okta {#okta}

Okta, Tuist için iki ayrı uygulama kullanır:

- Bir **OIDC Web Uygulaması** Tuist'te oturum açmak için.
- Bir **SCIM 2.0 Test App (Header Auth)** kullanıcıları ve grupları Tuist'e sağlamak için.

Kullanıcıların Okta ile oturum açması gerekiyorsa önce <.localized_link href="/guides/integrations/authentication/sso#okta">Okta SSO</.localized_link> işlevini yapılandırın, ardından aşağıdaki adımlarla SCIM sağlamayı yapılandırın.

### Adım 1: Tuist SCIM belirteci oluşturun {#okta-step-1}

1. Tuist'te, kuruluşunuzun **Kimlik Doğrulama** ayarlar sekmesine gidin.
2. İlgili **SCIM sağlama** bölümünde, **SCIM uç nokta URL'sini kopyalayın.**. `/scim/v2` ile bitmelidir.
3. Şuna tıklayın: **Token oluştur**.
4. Jetona bir ad verin (örneğin, `Okta`).
5. Oluşturulan tokenı kopyalayın. Tuist tokenı yalnızca bir kez gösterir.

### Adım 2: Okta SCIM uygulamasını ekleyin {#okta-step-2}

1. Okta yönetici panosunda şuraya gidin: **Uygulamalar > Uygulamalar > Uygulama Kataloğuna Göz At**.
2. Arayın ve ekleyin **SCIM 2.0 Test App (Header Auth)**.
3. Tanınabilir bir ad verin, örneğin `Tuist SCIM`.
4. SCIM test uygulaması için oturum açma ayarlarını tamamlayın. Tuist bu uygulamayı oturum açma için kullanmaz; oturum açma, SSO kılavuzundaki OIDC uygulaması tarafından yönetilir.

### Adım 3: API entegrasyonunu yapılandırın {#okta-step-3}

1. SCIM uygulamasının **Sağlama** sekmesinden kaybolduklarını doğrulayın.
2. Altında **Ayarlar > Entegrasyon**, tıklayın **API Entegrasyonunu Yapılandır** veya **Düzenle**.
3. İşaretleyin **API entegrasyonunu etkinleştirin**.
4. Tuist **SCIM uç nokta URL'sini kopyalayın.** Okta'nın **Base URL** alanına yapıştırın.
5. Tuist SCIM belirtecini **API Token** `Bearer ` ön ekiyle. Örneğin, `Bearer tuist_scim_...`. Okta bu alanı `Authorization` üstbilgisi olarak gönderir ve Tuist bir bearer belirteci bekler.
6. Etkinleştirin **Grupları İçe Aktar** Okta'nın Tuist'in SCIM gruplarını okumasını istiyorsanız.
7. Şuna tıklayın: **API Kimlik Bilgilerini Test Et**. Okta, entegrasyonun başarıyla doğrulandığını bildirmelidir.
8. Şuna tıklayın: **Kaydet**.

### Adım 4: Sağlama eylemlerini etkinleştirin {#okta-step-4}

1. SCIM uygulamasının **Sağlama** sekmesinde **Ayarlar > Uygulamaya**.
2. Şuna tıklayın: **Düzenle**.
3. Etkinleştir:
   - **Kullanıcı Oluştur**
   - **Kullanıcı Özniteliklerini Güncelle**
   - **Kullanıcıları Devre Dışı Bırak**
4. Şuna tıklayın: **Kaydet**.

### Adım 5: Kullanıcıları veya grupları atayın {#okta-step-5}

1. SCIM uygulamasının **Atamalar** sekmesinden kaybolduklarını doğrulayın.
2. Tuist'te hesapları sağlanacak kullanıcıları veya grupları atayın.
3. SSO ile oturum açabilmeleri gerekiyorsa, aynı kullanıcıları veya grupları Okta OIDC uygulamasına da atayın.
4. Tuist'in **Üyeler** sekmesini kontrol ederek atanan kullanıcıların kuruluşta göründüğünü doğrulayın.

Hesap sağlamayı kaldırmayı test etmek için Okta'da bir kullanıcının atamasını iptal edin veya kullanıcıyı devre dışı bırakın ve Tuist organizasyonunun **Üyeler** sekmesinden kaybolduklarını doğrulayın.

### Rol atama {#okta-assigning-roles}

Tuist'in üç <.localized_link href="/guides/server/accounts-and-projects#roles">rolü</.localized_link> vardır: `admin`, `user` ve `viewer` bulunur. Tuist, her rol için bir SCIM grubu sağlar: `Tuist Admins`, `Tuist Users` ve `Tuist Viewers`. Okta gruplarını bunlarla şu şekilde eşleştirin: **Group Push**:

1. Atamak istediğiniz her rol için bir Okta grubu seçin veya oluşturun ve bu grupları SCIM uygulamasının **Atamalar** sekmesinden kaybolduklarını doğrulayın.
2. Şundan emin olun: **Grupları İçe Aktar** özelliğinin API entegrasyonunda etkin olduğundan emin olun, ardından SCIM uygulamasının **İçe Aktar** sekmesini açın ve **Şimdi İçe Aktar** düğmesine tıklayarak Okta'nın Tuist'in gruplarından haberdar olmasını sağlayın.
3. SCIM uygulamasının **Grupları Yönlendir** sekmesini açın ve **Grupları Yönlendir > Grupları ada göre bul**.
4. seçeneğini seçin. Bir Okta grubu seçin, **Grubu Bağla** yönlendirme eylemi olarak seçin ve eşleşen Tuist grubunu seçin. Tuist, SCIM aracılığıyla grup oluşturmayı desteklemediğinden, yeni bir grup oluşturmak yerine mevcut bir gruba bağlanın.
5. Şuna tıklayın: **Kaydet** ve kalan roller için tekrarlayın.

Bağlı bir gruba kullanıcı eklemek, o kullanıcıya bu rolü verir. Kullanıcıyı gruptan çıkarmak, onu organizasyonun tek oturum açma üyelerini dahil ettiği varsayılan role geri taşır; bu rol, bir yönetici tarafından değiştirilmediği sürece `user` rolüdür. **Ayarlar > Kimlik Doğrulama**. Herhangi bir bağlı grupta olmayan kullanıcılar da bu rolü alır. Bir kullanıcıyı gruptan çıkarmak, onu organizasyondan çıkarmaz; bunu yapmak için Okta'da atamasını iptal edin veya kullanıcıyı devre dışı bırakın.

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID, Tuist için sağlama işlemini galeri dışı bir kurumsal uygulama üzerinden gerçekleştirir. Kullanıcıların aynı zamanda Entra ID ile oturum açması gerekiyorsa, önce <.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">Microsoft Entra ID SSO</.localized_link> yapılandırmasını yapın.

Tek oturum açma için kaydettiğiniz uygulama ile sağlama için kullandığınız kurumsal uygulama aynı olabilir. Sağlama işlemi, kurumsal uygulama girişi üzerinden yapılandırılır.

### Adım 1: Tuist SCIM belirteci oluşturun {#entra-step-1}

1. Tuist'te, kuruluşunuzun **Kimlik Doğrulama** ayarlar sekmesine gidin.
2. İlgili **SCIM sağlama** bölümünde, **SCIM uç nokta URL'sini kopyalayın.**. `/scim/v2` ile bitmelidir.
3. Şuna tıklayın: **Token oluştur**.
4. Tokena bir ad verin (örneğin, `Entra ID`).
5. Oluşturulan tokenı kopyalayın. Tuist tokenı yalnızca bir kez gösterir.

### 2. Adım: Sağlamayı yapılandır {#entra-step-2}

1. Microsoft Entra yönetim merkezinde **Kimlik > Uygulamalar > Kurumsal uygulamalar** ve Tuist uygulamasını açın.
2. Aç **Sağlama** ve **Sağlama Modu** olarak **Otomatik**.
3. Şunu ayarlayın: **Kiracı URL'si** Tuist SCIM uç noktası URL'si olarak.
4. Şunu ayarlayın: **Gizli Belirteç** Tuist SCIM belirteci olarak. Belirteci tek başına girin, `Bearer ` öneki olmadan; Entra ID şemayı kendisi ekler.
5. Şuna tıklayın: **Bağlantıyı Test Et**. Entra ID, sağlanan kimlik bilgilerinin yetkilendirildiğini bildirmelidir.
6. Yapılandırmayı kaydedin.

### Adım 3: Eşleştirme özniteliğini ayarlayın {#entra-step-3}

1. Altında **Eşlemeler**, açın **Microsoft Entra ID Kullanıcılarını Sağla**.
2. `userPrincipalName` veya `mail` değerinin SCIM `userName` özniteliğine eşlendiğini ve bu özniteliğin şunun için kullanılan öznitelik olduğunu doğrulayın **Eşleştirme önceliği 1**.
3. Varsa, eşleştirme özniteliklerinden `externalId` değerini kaldırın.

Tuist, sağlanan kullanıcıları `userName` üzerinden eşleştirir. Entra ID'nin `externalId` olarak gönderdiği dizin nesne tanımlayıcısını saklamaz, bu nedenle bu öznitelik üzerindeki bir filtre mevcut bir üyeyi bulamaz ve sağlama döngüleri öngörülemez şekilde davranabilir.

### Adım 4: Grup sağlamayı devre dışı bırak {#entra-step-4}

Altında **Eşlemeler**, ayarını **Microsoft Entra ID Gruplarını Sağla** devre dışı olarak yapın.

Tuist'in SCIM grupları, oluşturabileceğiniz dizin grupları yerine her kuruluş rolü için sabit bir gruptur, bu nedenle bir dizin grubu sağlama girişimi başarısız olur. Bunun yerine aşağıda açıklandığı gibi roller atayın.

### Adım 5: Kullanıcıları atayın ve sağlamayı başlatın {#entra-step-5}

1. Uygulamanın **Kullanıcılar ve gruplar** sekmesini açın ve Tuist'e sağlanması gereken kullanıcıları veya grupları atayın.
2. Geri dönün **Sağlama** ve başlatın.
3. Tuist'in **Üyeler** sekmesini kontrol ederek atanan kullanıcıların kuruluşta göründüğünü doğrulayın.

Entra ID kendi zamanlamasına göre, genellikle her 40 dakikada bir sağlama yapar, bu nedenle üyeler anında görünmez. Şunu kullanın **İsteğe bağlı sağla** seçeneğiyle tek bir kullanıcıyı hemen test edin.

Sağlamayı kaldırmayı test etmek için Entra ID'de bir kullanıcının atamasını kaldırın veya devre dışı bırakın ve Tuist kuruluşunun **Üyeler** sekmesinden kaybolduklarını doğrulayın.

Daha sonra sağlama kapsamını değiştirirseniz, örneğin **Sync all users and groups** olarak **Sync only assigned users and groups**, tıklayın **Sağlamayı yeniden başlat** düğmesine. Entra ID, yeni kapsamı, artık kapsamda olmayan kullanıcıların sağlamasını kaldırmak dahil olmak üzere, yalnızca yeniden başlatma sonrasında uygular.

### Rol atama {#entra-assigning-administrators}

Tuist'in üç <.localized_link href="/guides/server/accounts-and-projects#roles">rolü</.localized_link> vardır: `admin`, `user` ve `viewer`. Bunları Entra ID'den ayarlamak için:

1. Şurada **Uygulama kayıtları**, Tuist uygulamasını açın ve atamak istediğiniz her Tuist rolü için bir uygulama rolü ekleyin. Ayarlayın **İzin verilen üye türleri** olarak **Kullanıcılar/Gruplar** ve **Değer** `admin` olarak, , `user` veya `viewer`.
2. Kurumsal uygulamanın **Kullanıcılar ve gruplar** sekmesinde, her kullanıcıya veya gruba bu uygulama rollerinden birini atayın. Bir kullanıcı birden fazla uygulama rolüne sahip olabilir. Tuist en yetkili olanı uygular; burada `admin`, `user` rolünden ve `user` de `viewer` rolünden üstündür, bu nedenle farklı rollere eşlenmiş gruplara ait olan bir kullanıcı bunların en yükseğini alır.
3. Altında **Provisioning > Mappings**, açın **Advanced Options** açılır listesinden seçin **Edit target User attributes**. `roles` adında bir öznitelik ekleyin ve **Type** `String` olarak ayarlayın ve **Multi-Value** seçeneğini işaretleyin.
4. Altında **Provisioning > Mappings > Provision Microsoft Entra ID Users**, tıklayın **Add New Mapping**. Şunu ayarlayın: **Mapping type** olarak **Expression**, **Expression** `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])` olarak ve **Target attribute** eklediğiniz `roles` özniteliği olarak.
5. Sağlama kapsamını şu şekilde ayarlı tutun: **Sync only assigned users and groups**. `AssertiveAppRoleAssignmentsComplex`, şununla uyumlu değildir: **Sync all users and groups**.

`AssertiveAppRoleAssignmentsComplex`, bir kullanıcının sahip olduğu her uygulama rolünü gönderir ve ayrıca kaldırmaları da gönderir; bu nedenle Entra ID'de bir rolün kaldırılması, kullanıcının hâlâ sahip olduğu en yetkili role düşürülmesine neden olur. `roles[primary eq "True"].value` öğesine eşlenen `SingleAppRoleAssignment([appRoleAssignments])` de çalışır, ancak bu yalnızca tek bir rol gönderir ve Entra ID, bir kullanıcı birden fazla role sahip olduğunda hangisini seçeceği konusunda hiçbir garanti vermez.

Entra ID'de bir kullanıcının uygulama rollerini değiştirmek, bir sonraki sağlama döngüsünde Tuist rolünü günceller. Bir uygulama rolü olmadan veya `admin` dışındaki değerlerle sağlanan bir kullanıcı,, , `user` veya `viewer`, kuruluşun tek oturum açma üyelerini kaydettiği rolü alır; bu, bir yönetici şurada değiştirmediği sürece `user` rolüdür: **Ayarlar > Kimlik Doğrulama**.

## Yaşam döngüsü davranışı {#lifecycle-behavior}

Kimlik sağlayıcınız bir kullanıcıyı kullanıcı sağlama uygulamasına atadığında, Tuist e-posta adresi henüz Tuist tarafından bilinmiyorsa kullanıcıyı oluşturur ve ardından onu kuruluşa ekler. E-posta adresi zaten kuruluş dışındaki mevcut bir Tuist kullanıcısına aitse, Tuist bu kullanıcıyı yalnızca kuruluş kullanıcının kendisine ait olduğunu kanıtlayabildiğinde ekler ve bu konuda ona e-posta gönderir: e-posta adresi kuruluşun <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">doğrulanmış oturum açma e-posta etki alanı</.localized_link> içindedir (kendi barındırılan örneklerde, bir Okta veya özel sağlayıcının kayıtlı oturum açma e-posta etki alanı) veya kullanıcı kuruluşun tek oturum açma yöntemiyle oturum açmıştır. Aşağıda açıklandığı üzere, SCIM entegrasyonunuzun oluşturduğu ve kuruluşunuzun kendi kendine yönetmeye devam ettiği bir kullanıcı da geri eklenir. Aksi takdirde Tuist, bir kimlik sağlayıcının yalnızca e-posta adresini bilerek birini bir kuruluşa ve tek oturum açma gerekliliği altına çekmesini önlemek için isteği `409` hatasıyla reddeder. Bunun yerine bu kullanıcıları kuruluşun üyeler sayfasından davet edin; daveti kabul ettikten sonra, kimlik sağlayıcınız onları diğer tüm üyeler gibi yönetir ve onları kaldırdıktan sonra geri eklemek için yeni bir davet gerekir. Zaten Tuist hesabı olan kişilere kullanıcı sağlamayı kullanıma sunmak için, onları atamadan önce oturum açma e-posta etki alanını doğrulayın, böylece ilk kullanıcı sağlama döngüsü her biri için başarısız olmaz. Tuist ayrıca, bir kimlik sağlayıcının başka bir kuruluşun yönettiği bir hesabı sahiplenmesini önlemek için, başka bir kuruluşun SCIM entegrasyonunun oluşturduğu bir hesabı da `409` hatasıyla reddeder.

Kimlik sağlayıcınız, kullandığınız tek oturum açma sağlayıcısından bağımsız olarak, yalnızca hem mevcut hem de yeni e-posta <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">doğrulanmış oturum açma e-posta etki alanınız</.localized_link> içindeyse bir kullanıcının e-postasını (`userName`) değiştirebilir; bu nedenle kimlik sağlayıcınız e-postaları değiştirmeden önce bu etki alanını doğrulayın. Kendi barındırdığınız örneklerde, kayıtlı Okta veya özel sağlayıcı oturum açma e-posta etki alanı doğrulanmış sayılır. Bir etki alanını doğrulamak için tek oturum açmanın yapılandırılmış olması gerekir, bu nedenle yalnızca SCIM kullanan bir organizasyon e-postaları değiştiremez. Bir organizasyon yalnızca bir etki alanını doğrulayabileceğinden, kimlik sağlayıcınız kullanıcıları başka bir etki alanına taşıyamaz veya bir Çalışma Alanının diğer etki alanlarındaki e-postaları değiştiremez.

Organizasyonunuz ayrıca hesabı kendi kendine yönetmeye devam etmelidir. Bu, Tuist'in hesabı SCIM entegrasyonunuz aracılığıyla oluşturduğu ve o zamandan beri kullanıcının bir parola belirlemediği, organizasyonunuzun tek oturum açma sağlayıcısı dışında bir sağlayıcıyla oturum açmadığı, bir ajan kaydı talep etmediği veya başka bir organizasyona katılmadığı anlamına gelir. Oturum açmış ve ardından tek oturum açma bağlantısı kaldırılmış bir kullanıcı (örneğin, üyeler sayfasından kaldırılarak), yalnızca e-postası doğrulanmış oturum açma e-posta etki alanınızda olduğunda ve Google ile bir kez daha oturum açtığında yeniden yönetiliyor sayılır. Bir kullanıcı hesabı başka bir şekilde oturum açarak sahiplendiğinde, bu oturum açma bağlantısı daha sonra kaldırılsa bile hesap ona ait kalır. Tuist, bu koşulları karşılamayan bir değişikliği `400` ve `mutability` SCIM hata türüyle reddeder. Kimlik doğrulama uygulaması kayıtlıyken de aynı şekilde reddeder, böylece yeni bir e-posta uygulamayı atlatmak için kullanılamaz: kullanıcı uygulamayı kapatır, kimlik sağlayıcınız değişikliği gönderir ve kullanıcı uygulamayı yeniden yapılandırır. Tuist, aynı istekte gönderilen bir devre dışı bırakma işlemini yine de uygular, ancak rol değişikliğini uygulamaz. Tuist ayrıca, başka bir organizasyonun doğruladığı bir oturum açma etki alanına ve tuist.dev üzerinde Tuist'in kendi etki alanına kullanıcı oluşturmayı veya kullanıcıları bu etki alanlarına yeniden adlandırmayı reddeder. Yeniden adlandırma, kullanıcının eski adresin kontrolünü kanıtladığına dair kaydı temizler.

Doğrulanmış oturum açma e-posta etki alanınızın dışındaki bir adresin sahibi, SCIM entegrasyonunuzun oluşturduğu bir hesabı parolasını sıfırlayarak, kuruluşunuzun tek oturum açma sağlayıcısı dışında bir sağlayıcıyla oturum açarak veya bir ajan bağlamak için adresi kanıtlayarak talep ettiğinde, kuruluşunuzdaki üyeliği sona erer çünkü bunu asla kabul etmemiştir. Kuruluşun tek üyesi ise üyelik devam eder. Kimlik sağlayıcınız o zaman bu kullanıcı için `404` ve tekrar oluşturmaya çalışırsa `409` hatası alır. Onları tekrar eklemek için üyeler sayfasından davet edin veya bir hesabı talep etmenin üyeliği etkilememesi için sağlama işleminden önce oturum açma e-posta etki alanını doğrulayın. Kendi sunucunuzda barındırılan örneklerde, bir Okta veya özel sağlayıcının kayıtlı oturum açma e-posta etki alanı doğrulanmış olarak sayılır.

Kimlik sağlayıcınız kullanıcının atamasını kaldırdığında veya onu devre dışı bıraktığında, Tuist kullanıcı kaydını ve kendisine ait tüm çalışmaları koruyarak organizasyon rolünü kaldırır. Otomatik kayıt, organizasyonunuz daha sonra bu özelliği açsa bile, erişimi kaldırılmış bir kullanıcıyı geri eklemez; bunu yalnızca kimlik sağlayıcınızın kullanıcıyı yeniden sağlaması, bir davet göndermesi veya bir yöneticinin kullanıcıyı eklemesi yapabilir. Organizasyonunuz tek oturum açma kullanıcılarını otomatik olarak kaydettiğinde, Tuist otomatik kaydın onları organizasyonda tutmaması için tek oturum açmanızı, üyeler sayfasından bir üyeyi kaldırmanın yaptığı gibi, hesaplarıyla olan bağlantısını keser. Kullanıcı tek oturum açmanız aracılığıyla tekrar oturum açana kadar, kimlik sağlayıcınız onları yalnızca e-postaları doğrulanmış oturum açma e-posta etki alanınızdaysa, organizasyonunuz hesabı yukarıda açıklandığı gibi kendi başına yönetiyorsa veya SCIM entegrasyonunuzun oluşturduğu bir kullanıcı için e-postaları Google Workspace etki alanınızdaysa ve hesabı başka bir şekilde talep etmemişse geri ekleyebilir. Erişim kaldırma işlemi, aynı Tuist kullanıcısının başka organizasyonlara da ait olabilmesi nedeniyle kullanıcıyı genel düzeyde devre dışı bırakmaz.

Tuist üç sentetik SCIM grubunu kullanıma sunar: `Tuist Admins`, `Tuist Users` ve `Tuist Viewers`. Bir gruba üye eklemek, onların kuruluş rolünü belirler. Bir üyeyi mevcut rolüyle eşleşen gruptan çıkarmak onları kayıt rolüne geri taşır ve üyelik ancak kullanıcı ataması kaldırıldığında veya devre dışı bırakıldığında sona erer. Kimlik sağlayıcıları, rolleri bir kullanıcıdaki SCIM `roles` özniteliği aracılığıyla da ayarlayabilir; değer `admin`, `user` veya `viewer`. Birden fazla değer gönderen bir kimlik sağlayıcı, bunların en ayrıcalıklı olanını alır; burada `admin`, `user`'dan ve `user`, `viewer`'dan üstündür.

## Desteklenen SCIM özellikleri {#supported-scim-features}

Tuist, kimlik sağlayıcılarının yaşam döngüsü yönetimi için ihtiyaç duyduğu SCIM 2.0 uç noktalarını destekler:

- `POST`, `GET`, `PUT`, `/Users` için `PATCH` ve `DELETE`.
- `/Groups` için `GET` ve `PATCH`.
- `/ServiceProviderConfig` için SCIM keşif uç noktaları, `/ResourceTypes` ve `/Schemas`.
