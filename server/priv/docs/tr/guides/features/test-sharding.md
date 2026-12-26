---
{
  "title": "Test Parçalama",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Parçalama ile testlerinizi birden fazla CI çalıştırıcısına dağıtarak test paketinizi hızlandırın."
}
---
# Test Parçalama {#test-sharding}

Modern CI sunucuları, belirli bir dereceye kadar test paralelleştirmesine olanak tanıyan çok çekirdekli ortamlar sunar. Ancak, tek bir sunucunun sunabileceklerinin ötesine geçmeniz gereken senaryolar vardır; örneğin, aynı anda çalıştırabileceğiniz simülatör sayısıyla sınırlı olduğunuzda veya test paketiniz tek bir makineye sığmadığında.

Bu gibi durumlarda, testleri birden fazla CI çalıştırıcısına dağıtan ve sonuçları tekrar birleşik bir görünümde toplayan bir sisteme ihtiyacınız vardır. Test parçalama tam olarak bunu yapar.

Tuist, yükü parçalar arasında akıllıca dengelemek için geçmiş test zamanlama verilerinden yararlanarak bir [bin-packing algoritması](https://en.wikipedia.org/wiki/Bin_packing_problem), böylece her çalıştırıcı aşağı yukarı aynı sürede tamamlanır. Tüm parçalardan gelen sonuçlar otomatik olarak <.localized_link href="/guides/features/test-insights">Test İçgörüleri</.localized_link> içinde toplanır ve bu da tüm parçalar üzerinde test paketinizin tek ve birleşik bir görünümünü sunar. Parçalama gerçek süreyi kısaltır ancak makine süresini artırabilir; [Yavaş testler](https://tuist.dev/solutions/slow-tests) ve [CI maliyetleri](https://tuist.dev/solutions/ci-costs) bu iki faktörü nasıl dengeleyeceğinizi açıklar.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Shard Xcode tests across parallel CI runners."
    link="/guides/features/test-sharding/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Shard tests in Tuist generated projects across parallel CI runners."
    link="/guides/features/test-sharding/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Shard Gradle tests across parallel CI runners."
    link="/guides/features/test-sharding/gradle"
/>
  <.home_card
    title="Elixir"
    details="Shard the tests of your Elixir project across parallel CI runners."
    link="/guides/features/test-sharding/elixir"
/>
  <.home_card
    title="Rust"
    details="Distribute Cargo test targets across parallel CI workers."
    link="/guides/features/test-sharding/rust"
/>
  <.home_card
    title="Struo"
    details="Distribute discovered Struo test batches across CI workers with a hosted plan and combined results."
    link="/guides/features/test-sharding/struo"
/>
</.home_cards>
