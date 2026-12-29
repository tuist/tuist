---
{
  "title": "Gradle derleme önbelleği: CI ve ekibiniz için uzak önbellek kurulumu",
  "titleTemplate": ":title · Tuist",
  "description": "Tuist eklentisi ve org.gradle.caching=true ile bir Gradle uzak derleme önbelleği kurun, böylece CI ve geliştiriciler görevleri yeniden çalıştırmak yerine görev çıktılarını yeniden kullanır."
}
---
# Gradle derleme önbelleği {#gradle-cache}

Tuist bir Gradle uzak derleme önbelleğidir: Gradle eklentisi [Gradle'ın yerleşik derleme önbelleğini](https://docs.gradle.org/current/userguide/build_cache.html) paylaşımlı bir sunucuya bağlar; böylece CI ve her geliştirici makinesi görevleri yeniden çalıştırmak yerine görev çıktılarını yeniden kullanır. Bir görevin çıktıları zaten önbelleğe alındığında, Gradle yürütmeyi atlar ve sonucu Tuist'ten çekerek ekibiniz ve CI ortamlarınız arasında derleme süresinden tasarruf sağlar. Tuist'in Gradle derlemelerine derleme içgörüleri ve test içgörüleri gibi eklediği diğer özellikler için bkz. [Tuist ile Gradle](https://tuist.dev/build-systems/gradle); Develocity ile karşılaştırıyorsanız bkz. [Develocity vs Tuist](https://tuist.dev/compare/develocity). Gradle'ın yerel ve uzak derleme önbelleklerinin güncellik kontrollerinden ve yapılandırma önbelleğinden nasıl farklılaştığını öğrenmek için bkz. <.localized_link href="/references/concepts/build-cache#gradle">Derleme önbelleği nedir?</.localized_link>. Yavaş bir derlemenin hangi bölümünü önbelleğin ortadan kaldırdığını ve projede öncelikle nelerin düzeltilmesi gerektiğini öğrenmek için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds).

Kurulumu yapıldıktan sonra <.localized_link href="/guides/install-gradle-plugin">Tuist Gradle eklentisi</.localized_link> için Gradle'ın derleme önbelleğini aşağıdaki `gradle.properties` dosyada etkinleştirmeniz de gerekir:

```properties
org.gradle.caching=true
```

Bunu yapmazsanız Gradle, uzak bir önbellek yapılandırılmış olsa bile derleme önbelleği alt sistemini etkinleştirmez ve tüm görevler önbelleği isabetsiz şekilde veya önbelleği doldurmadan çalışır. Etkinleştirildiğinde Gradle, Tuist'i uzak derleme önbelleği olarak kullanır; önbellek isabetlerinde önbelleğe alınmış görev çıktılarını indirir ve görev yürütüldükten sonra bunları yükler.

## Önbellek yükleme politikası {#cache-upload-policy}

Varsayılan olarak eklenti, artefaktları hem uzak önbellekten indirir hem de uzak önbelleğe yükler. Yüklemeleri `push` bloğundaki `buildCache` seçeneği ile kontrol edebilirsiniz:

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

Yaygın bir kalıp, yerel ortamları salt okunur tutarken, artefaktları yalnızca derlemelerin tekrarlanabilir olduğu CI'dan yüklemektir:

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

Bu kurulumla yerel derlemeler, yükleme yapmadan önbelleğe alınmış artefaktlardan yararlanırken, CI derlemeleri ekibin geri kalanı için önbelleği doldurur.

## Sürekli entegrasyon {#continuous-integration}

CI ortamlarında, <.localized_link href="/guides/server/authentication#continuous-integration">Kimlik doğrulama kılavuzunda</.localized_link> yer alan yöntemlerden birini kullanarak kimlik doğrulaması yapın. GitHub Actions, CircleCI ve <.localized_link href="/guides/server/authentication#bitrise">güven ilkesi</.localized_link> yapılandırılmış Bitrise ortamlarında eklenti, CI sağlayıcısının OIDC belirtecini kendisi takas eder; bu nedenle GitHub Actions için `permissions: id-token: write` izni yeterlidir ve `TUIST_TOKEN` gizli anahtarına veya Tuist CLI'ye gerek duyulmaz. Örnek bir iş akışı için <.localized_link href="/guides/install-gradle-plugin#authenticate">Ekibinizi ve sürekli entegrasyonu kimlik doğrulama</.localized_link> kılavuzuna bakabilirsiniz.
yöntemlerden biriyle kimlik doğrulaması yapın. Sağlayıcıya özgü CI örnekleri için <.localized_link href="/guides/integrations/continuous-integration">Sürekli Entegrasyon kılavuzuna</.localized_link> bakın.

### Yerel derleme önbelleğini devre dışı bırakma {#disabling-the-local-build-cache}

Gradle hem yerel hem de uzak bir derleme önbelleği tutar. Yerel derleme önbelleği, görev çıktılarını disk üzerinde depolar. `~/.gradle/caches/build-cache-1`.

Tuist uzak derleme önbelleği olarak yapılandırıldığında, CI'da yerel derleme önbelleğini devre dışı bırakmanız önerilir. Bu, CI çalıştırıcılarında yinelenen artefaktların depolanmasını önler ve derlemelerin uzak önbelleği ekibin geri kalanı için her zaman yeni girdilerle doldurmasını sağlar.

CI'da Gradle'ın yerel derleme önbelleğini yapılandırma dosyanızda devre dışı bırakın. `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

Bu, yerel derleme önbelleğini yerel geliştirme için kullanılabilir tutarken, Tuist'in uzak önbelleğinin artefakt paylaşımını yönettiği CI'da devre dışı bırakır.

## Yapılandırma başvurusu {#configuration-reference}

Aşağıdaki `buildCache` bloğu şunları destekler:

| Seçenek | Tür | Varsayılan | Açıklama |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | Uzak derleme önbelleğinin etkin olup olmadığı. |
| `push` | `Boolean` | `true` | Görev çıktılarının uzak önbelleğe yüklenip yüklenmeyeceği. |
| `allowInsecureProtocol` | `Boolean` | `false` | Güvenli olmayan HTTP bağlantılarına izin verilip verilmeyeceği. |
