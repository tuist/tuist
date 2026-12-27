---
{
  "title": "smolagents",
  "titleTemplate": ":title · Sandboxes · Özellikler · Kılavuzlar · Tuist",
  "description": "tuist-smolagents paketiyle, bir smolagents CodeAgent'in Tuist Sandbox'larında yazdığı kodu Linux'ta veya Xcode ile macOS'te çalıştırın."
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) Hugging Face'in ajan kütüphanesidir. `CodeAgent` her işlemi Python kodu olarak yazar ve bir [kod yürütücüsü](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) bu kodun nerede çalışacağına karar verir. `tuist-smolagents` paketi bunu bir Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> ortamında, Linux'ta veya Xcode'lu bir Mac'te çalıştırır; böylece bir `CodeAgent` Apple platformu kodlarını derleyip test edebilir. Model hâlâ makinenizde çalışır; sandbox'a gidip gelen yalnızca ajanın kodu ve çıktısıdır.

## Kurulum {#install}

```bash
pip install tuist-smolagents
```

Paket, Python 3.10 veya sonraki bir sürümü ve `smolagents` 1.25.0 veya sonraki bir sürümü gerektirir.

## Kimlik Doğrulama {#authenticate}

`account:sandboxes:write` kapsamına sahip bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve bunu hesabınızın tanıtıcısıyla ayarlayın:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

Bunları kod içinde `token` ve `account_handle` olarak da iletebilirsiniz.

## Sandbox'ta CodeAgent Çalıştırma {#agent}

Ajana `executor` olarak bir `TuistExecutor` geçirin. Ajanı bir bağlam yöneticisi olarak kullanmak, ajan bittiğinde sandbox'ı siler. Bu ajan, Mac üzerindeki Swift araç zincirini kontrol eder:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

Sandbox, ajan için tek bir Python sürecini canlı tutar; böylece smolagents'in diğer yürütücülerinde olduğu gibi değişkenler ve içe aktarımlar bir adımdan diğerine aktarılır. Her adımın günlükleri, `xcodebuild` veya `swift test` gibi başlattığı süreçlerin çıktısını içerir, böylece ajan derleyici hatalarını görür. Bağlam yöneticisi olmadan, sandbox'ı silmek için `agent.cleanup()` veya `executor.cleanup()` çağırın.

`additional_imports`, sandbox'ta `pip install` ile kurulacak paketleri listeler. smolagents, ajanın `additional_authorized_imports` değerlerini kendiniz oluşturduğunuz bir yürütücüye iletmez, bu yüzden bunları her iki yerde de listeleyin. `subprocess` gibi standart kütüphane modülleri atlanır.

## Linux veya macOS Seçimi {#platforms}

`platform` değerini `darwin` olarak ayarlamadığınız sürece Sandbox'lar Linux üzerinde çalışır. `create_kwargs`, bir sandbox'ın ömrü, boyutu veya Xcode sürümü gibi diğer tüm alanlarını kabul eder:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

Mevcut sürümler ve boyutlar için <.localized_link href="/guides/features/sandboxes#xcode">Xcode Seçimi</.localized_link> ve <.localized_link href="/guides/features/sandboxes#platforms">Linux ve macOS</.localized_link> bölümlerine bakın. Bir sandbox varsayılan olarak iki saat yaşar; `lifetime_seconds` bir güne kadar ayarlanabilir.

Tüm ana makineler meşgul olduğunda, yürütücü beş dakikaya kadar sandbox talep etmeye devam eder; `capacity_wait_seconds` bu süreyi değiştirir.

## Sınırlar {#limits}

smolagents'in diğer uzak yürütücüleri gibi, `TuistExecutor` yönetilen ajanları desteklemez. Ajanın döndürdüğü değerler JSON olarak iletilir; sandbox'taki koda güvendiğiniz durumlarda, yalnızca pickle'ın taşıyabileceği değerleri de kabul etmek için `allow_pickle=True` ayarlayın, çünkü pickle açma işlemi rastgele kod çalıştırabilir.
