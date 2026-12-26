---
{
  "title": "Gradle Test İçgörüleri",
  "titleTemplate": ":title · Test İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Test performansını izlemek için Tuist panosunda Gradle test analizlerini takip edin."
}
---
# Gradle test içgörüleri {#gradle-test-insights}

> [!ÖNEMLİ]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/gradle-project">Gradle projesiyle başlayın</.localized_link> kılavuzunda açıklandığı üzere `dev.tuist` Gradle eklentisinin uygulanmış olması..

Tuist'in Gradle eklentisi, her test görevi yürütmesinden sonra test sonuçlarını otomatik olarak yükleyerek test performansını ve kararsız testleri doğrudan Tuist panosunda görmenizi sağlar.

Eklenti uygulandığında test içgörüleri otomatik olarak toplanır. Ek yapılandırma gerekmez.

Test içgörülerinize Tuist panosundan erişebilir ve zaman içinde nasıl geliştiğini görebilirsiniz:

![Test içgörülerinin yer aldığı pano](/images/guides/features/build-insights/tests-dashboard.png)

## Neler takip edilir {#what-is-tracked}

Eklenti, aşağıdakiler de dahil olmak üzere tüm Gradle `Test` görevlerinden sonuçları toplar:
- Her test senaryosunun başarılı/başarısız durumu ve süresi
- Test paketi ve sınıf yapısı
- Çalıştırmalar arası kararsız test tespiti

Testlerinizin hangi kodu yürüttüğünü de yüklemek için <.localized_link href="/guides/features/test-code-coverage/gradle">kod kapsamını</.localized_link> etkinleştirin.

## Yükleme davranışını yapılandırma {#configure-upload-behavior}

Varsayılan olarak:
- Test sonuçları yerel derlemeler için arka planda yüklenir.
- Kısa ömürlü ajanlarda telemetri kaybını önlemek için test sonuçları CI çalıştırmalarında ön planda yüklenir.

`settings.gradle.kts` dosyanızdaki `tuist` bloğunda `uploadInBackground` kullanarak bu davranışı geçersiz kılabilirsiniz.:

```kotlin
tuist {
    uploadInBackground = false // always upload in the foreground
}
```

### Git geçmişi {#git-history}

CI ortamında eklenti, bir test çalıştırmasını bildirirken checkout'un commit geçmişini de yükler: commit SHA'leri, ebeveynleri, commit tarihleri ve çalıştırmanın ile pull request'in temel dalının bulunduğu dal. Hiçbir dosya içeriği, commit mesajı veya yazar yüklenmez. Bu, Tuist'e hangi commit'lerin varsayılan dalınıza geldiğini, örneğin birleştirme kuyruğunun test ettiği commit'leri bildirir. Eklenti, checkout'un zaten sahip olduğu geçmişi okur ve checkout temel dala sahip olmadığında, uzak depodan en son commit'i ister (`git ls-remote`). Kod kapsamı dışında geçmişi getirmez. Kod kapsamı ile birlikte, bir pull request'in hangi daldan ayrıldığını bulmak ve Tuist'in zaten sahip olduğu commit'lere ulaşmak için sığ bir checkout, dosya içerikleri olmadan derinleştirilir; böylece bir commit, üzerinde durduğu ebeveyni olmadan asla yüklenmez.

| Değişken | Etki |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Herhangi bir Git geçmişini okumaz veya yüklemez. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Uzak depoyla iletişime geçmeden yalnızca checkout'u okur. |
| `TUIST_GIT_BRANCH=<branch>` | Çalıştırmanın dalını, CI sağlayıcısının ve checkout'un belirlediği isimlerin önüne geçirir. Tuist'in tanımadığı ve bir dal yerine doğrudan bir commit checkout eden CI sistemlerinde kullanın; aksi takdirde bu çalıştırmaların dal bilgisi olmaz. |
