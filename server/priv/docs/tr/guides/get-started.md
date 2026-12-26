---
{
  "title": "Başlarken",
  "titleTemplate": ":title · Kılavuzlar · Tuist",
  "description": "Uygulamanızın bugün nasıl oluşturulduğuna uygun Tuist yolunu seçin: Xcode, oluşturulan Xcode projeleri, Gradle, Elixir, Rust, Bazel veya Struo."
}
---
# Başlarken {#get-started}

Uygulamanızın bugün nasıl oluşturulduğuna uygun yolu seçin. Her biri ne kurulacağını, önbelleğe alma, içgörüler ve test özelliklerinin nasıl etkinleştirileceğini ve kurulumun uçtan uca nasıl doğrulanacağını adım adım anlatır. Bunları bağımsız olarak benimseyebilir veya birden fazla platformda yayınlıyorsanız bunları birleştirebilirsiniz.

Çoğu yol <.localized_link href="/guides/install-tuist">Tuist komut satırı arayüzünü</.localized_link> kullanır. Elixir Hex paketini kullanır ve Struo kendi yerel Tuist sağlayıcısı üzerinden bağlanır; bunların hiçbiri entegrasyon için Tuist CLI gerektirmez.

## MCP ile hesap ve proje oluşturma {#account-and-project}

Agent'lar, Tuist CLI'ı kurmaya veya panoda gezinmeye gerek kalmadan `https://tuist.dev/mcp` adresindeki <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP uç noktası</.localized_link> üzerinden Tuist'i sağlayabilir:

1. MCP bağlantısının kimliğini kullanıcı olarak doğrulayın. Bağlı bir çalışma alanının salt okunur kimliği, anonim bir kayıt veya bir derleme/CI belirteci hesap veya proje oluşturamaz. MCP kimlik doğrulama kılavuzu tarayıcı yetkilendirmesini ve desteklenen başsız `auth.md` taleplerini kapsar; kullanıcı onayı ve kurumsal SSO geçerliliğini korur.
2. `list_accounts` komutunu çağırın ve `can_create_projects: true` ile hedeflenen kişisel veya kuruluş hesabını seçin. Yeni bir ekip hesabı gerektiğinde, kararlaştırılan `handle` ile `create_organization` komutu oturum açmış kullanıcı için bunu oluşturur; bu, kullanıcı kaydının yerini almaz. Yineleyen bir hesap oluşturmak yerine mevcut bir hesabı yeniden kullanın.
3. Hedeflenen projeyi kontrol etmek için `list_projects` komutunu çağırın. Yoksa, `account_handle` ile `create_project` komutunu çağırın, `project_handle` ve açık bir `build_system` belirtin, ardından `get_project` ile okuyun. Değerler `xcode`, `gradle`, `bazel`, `mix`, `cargo` ve `once` (Struo) olabilir. Derleme sistemini açıkça seçmek, varsayılan olarak bir Xcode projesi oluşturulmasını önler.
4. Depoyu düzenleyerek ve derleme araçlarını çalıştırarak aşağıdaki eşleşen yerel entegrasyonu yapılandırın. MCP barındırılan kaynakları yönetir; bir çekirdeği düzenlemez veya yerel bir derleme çalıştırmaz. Gradle ve Bazel ayrıca MCP üzerinden `get_gradle_integration_guide` ve `get_bazel_integration_guide` komutlarını kullanıma sunar.
5. Ayrı bir <.localized_link href="/guides/server/authentication#continuous-integration">derleme kimlik doğrulaması</.localized_link> sağlayın ve gerçek derleme/test raporlarını MCP üzerinden doğrulayın. MCP kimlik bilgisi yerel derleme araçlarında oturum açmaz. Desteklenen bir iş yükü kimliği veya kapsamlı `TUIST_TOKEN` tarayıcı oturum açmayı önler; yerel entegrasyon bir CLI gerekip gerekmediğini belirler.

Bir hesap yöneticisi, derleme kimlik doğrulaması için isteğe bağlı olarak tek bir Amp projesiyle sınırlandırılarak bir Amp çalışma alanını yetkilendirmek üzere `connect_amp_workspace` komutunu kullanabilir. Bu, önbellek yüklemeleri de dahil olmak üzere CI erişimini şuraya verir: **hesaptaki mevcut ve gelecekteki tüm Tuist projelerine**, bu nedenle yöneticinin bu güven bağlantısını onaylaması gerekir. Orb hesap/proje yönetimi vermez. Desteklenen ortamlar ve yenileme için bkz. <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect kimlik doğrulaması</.localized_link>.

## Xcode projesi {#existing-xcode-project}

Mevcut Xcode projenizi veya çalışma alanınızı koruyun ve Tuist özelliklerini tek tek ekleyin. Proje oluşturma gerekmez.

<.localized_link href="/guides/get-started/existing-xcode-project">Bir Xcode projesiyle başlayın →</.localized_link>

## Oluşturulan Xcode projesi {#generated-xcode-project}

Tuist'in Xcode projenizi Swift bildirimlerinden tanımlamasına ve oluşturmasına izin verin. Oluşturulan projeler, modüler Xcode projelerinin karmaşıklığını grafiklerin kısa ve bildirimsel bir açıklamasına sıkıştırır ve <.localized_link href="/guides/features/cache/module-cache">modül önbelleği</.localized_link> ile <.localized_link href="/guides/features/selective-testing/generated-xcode-project">seçici test</.localized_link> için kesin bir gerekliliktir..

<.localized_link href="/guides/get-started/generated-xcode-project">Oluşturulan bir projeyle başlayın →</.localized_link>

## Gradle projesi {#gradle-project}

`dev.tuist` Gradle eklentisi aracılığıyla bir Gradle projesini Tuist'in uzak önbelleğine, derleme içgörülerine ve test içgörülerine bağlayın.

<.localized_link href="/guides/get-started/gradle-project">Bir Gradle projesiyle başlayın →</.localized_link>

## Elixir projesi {#elixir-project}

`tuist_ex` Hex paketi aracılığıyla bir Elixir projesini Tuist'in derleme içgörülerine, test içgörülerine, kararsız test algılamaya ve test parçalamaya bağlayın.

<.localized_link href="/guides/get-started/elixir-project">Bir Elixir projesiyle başlayın →</.localized_link>

## Rust projesi {#rust-project}

Derlemeleri ve tek tek test sonuçlarını (doctest'ler dahil) bildirmek ve kararsız testleri araştırmak için Tuist CLI aracılığıyla Cargo'yu çalıştırın.

<.localized_link href="/guides/get-started/rust-project">Bir Rust projesiyle başlayın →</.localized_link>

## Bazel projesi {#bazel-project}

Önbellek isabetlerini ve içgörüleri ekibiniz ve CI arasında paylaşmak için bir Bazel çalışma alanını Tuist'in Uzak Yürütme API'si önbelleğine ve Derleme Olayı Hizmetine yönlendirin.

<.localized_link href="/guides/get-started/bazel-project">Bir Bazel projesiyle başlayın →</.localized_link>

## Struo projesi {#struo-project}

<a id="once-project"></a>

Paylaşılan önbelleğe alma, canlı derleme ve test içgörüleri, barındırılan test parçalama ve uygulama önizlemeleri için Struo'nun önbelleğe alınabilir komut dosyalarını ve derleme grafiklerini Tuist'e bağlayın.

<.localized_link href="/guides/get-started/struo-project">Bir Struo projesiyle başlayın →</.localized_link>
