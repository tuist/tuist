---
{
  "title": "Dizinler",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist'in yapılandırma, önbellek ve durum dizinlerini nasıl düzenlediğini öğrenin."
}
---
# Dizinler {#directories}

Tuist, sistem üzerindeki dosyalarını aşağıdaki kurallara göre birkaç dizin arasında düzenler [XDG Base Directory Specification](https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html) standardına uygun olarak birkaç dizin arasında düzenler. Bu, yapılandırma, önbellek ve durum dosyalarını yönetmek için temiz ve standart bir yol sağlar.

## Desteklenen ortam değişkenleri {#supported-environment-variables}

Tuist hem standart XDG değişkenlerini hem de Tuist'e özgü önekli varyantları destekler. Tuist'e özgü varyantlar (şu önekle başlayan `TUIST_` önekiyle) önceliklidir ve Tuist'i diğer uygulamalardan ayrı olarak yapılandırmanıza olanak tanır.

### Yapılandırma dizini {#configuration-directory}

**Ortam değişkenleri:**
- `TUIST_XDG_CONFIG_HOME` (öncelik alır)
- `XDG_CONFIG_HOME`

**Varsayılan:** `~/.config/tuist`

**Kullanım amacı:**
- Sunucu kimlik bilgileri (`credentials/{host}.json`)

**Örnek:**
```bash
# Set Tuist-specific config directory
export TUIST_XDG_CONFIG_HOME=/custom/config
tuist auth login

# Or use standard XDG variable
export XDG_CONFIG_HOME=/custom/config
tuist auth login
```

### Önbellek dizini {#cache-directory}

**Ortam değişkenleri:**
- `TUIST_XDG_CACHE_HOME` (öncelik alır)
- `XDG_CACHE_HOME`

**Varsayılan:** `~/.cache/tuist`

**Kullanım amacı:**
- **Plugins**: İndirilmiş ve derlenmiş eklenti önbelleği
- **ProjectDescriptionHelpers**: Derlenmiş proje tanımı yardımcıları
- **Manifests**: Önbelleğe alınmış manifest dosyaları
- **Projects**: Oluşturulan otomasyon projesi önbelleği
- **EditProjects**: Düzenleme komutu için önbellek
- **Runs**: Test ve derleme çalıştırması analiz verileri
- **Binaries**: Derleme yapıtı ikili dosyaları (ortamlar arası paylaşılamaz)
- **SelectiveTests**: Seçici test önbelleği

**Örnek:**
```bash
# Set Tuist-specific cache directory
export TUIST_XDG_CACHE_HOME=/tmp/tuist-cache
tuist cache

# Or use standard XDG variable
export XDG_CACHE_HOME=/tmp/cache
tuist cache
```

### Durum dizini {#state-directory}

**Ortam değişkenleri:**
- `TUIST_XDG_STATE_HOME` (öncelik alır)
- `XDG_STATE_HOME`

**Varsayılan:** `~/.local/state/tuist`

**Kullanım amacı:**
- **Oturumlar**: Oturum günlükleri ve ağ kayıtları (`sessions/{uuid}/`)
- **Kilitler**: Kimlik doğrulama kilit dosyaları (`{handle}.sock`)

**Örnek:**
```bash
# Set Tuist-specific state directory
export TUIST_XDG_STATE_HOME=/var/log/tuist
tuist generate

# Or use standard XDG variable
export XDG_STATE_HOME=/var/log
tuist generate
```

## Öncelik sırası {#precedence-order}

Hangi dizinin kullanılacağını belirlerken Tuist, ortam değişkenlerini şu sırayla kontrol eder:

1. **Tuist'e özgü değişken** (örneğin, `TUIST_XDG_CONFIG_HOME`)
2. **Standart XDG değişkeni** (örneğin, `XDG_CONFIG_HOME`)
3. **Varsayılan konum** (örneğin, `~/.config/tuist`)

Bu sayede şunları yapabilirsiniz:
- Tüm uygulamalarınızı tutarlı bir şekilde düzenlemek için standart XDG değişkenlerini kullanın
- Tuist için farklı konumlara ihtiyaç duyduğunuzda Tuist'e özgü değişkenlerle geçersiz kılın
- Herhangi bir yapılandırma yapmadan mantıklı varsayılan değerlere güvenin

## Yaygın kullanım durumları {#common-use-cases}

### Tuist'i projeye göre yalıtma {#isolating-tuist-per-project}

Tuist'in önbelleğini ve durumunu projeye göre yalıtmak isteyebilirsiniz:

```bash
# In your project's .envrc (using direnv)
export TUIST_XDG_CACHE_HOME="$PWD/.tuist/cache"
export TUIST_XDG_STATE_HOME="$PWD/.tuist/state"
export TUIST_XDG_CONFIG_HOME="$PWD/.tuist/config"
```

### CI/CD ortamları {#ci-cd-environments}

CI ortamlarında geçici dizinler kullanmak isteyebilirsiniz:

```yaml
# GitHub Actions example
env:
  TUIST_XDG_CACHE_HOME: /tmp/tuist-cache
  TUIST_XDG_STATE_HOME: /tmp/tuist-state

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: tuist generate
      - name: Upload logs
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-logs
          path: /tmp/tuist-state/logs/*.log
```

### Yalıtılmış dizinlerle hata ayıklama {#debugging-with-isolated-directories}

Sorunları hata ayıklarken temiz bir başlangıç yapmak isteyebilirsiniz:

```bash
# Create temporary directories for debugging
export TUIST_XDG_CACHE_HOME=$(mktemp -d)
export TUIST_XDG_STATE_HOME=$(mktemp -d)
export TUIST_XDG_CONFIG_HOME=$(mktemp -d)

# Run Tuist commands
tuist generate

# Clean up when done
rm -rf $TUIST_XDG_CACHE_HOME $TUIST_XDG_STATE_HOME $TUIST_XDG_CONFIG_HOME
```
