---
{
  "title": "Yetenekler",
  "titleTemplate": ":title · Ajan tabanlı kodlama · Özellikler · Kılavuzlar · Tuist",
  "description": "Kodlama ajanlarının proje geçişi gibi yaygın Tuist görevlerini gerçekleştirmek için kullanabileceği önceden hazırlanmış yetenekler."
}
---

# Yetenekler

Yetenekler, karmaşık ve çok adımlı Tuist görevlerini gerçekleştirmek için önceden hazırlanmış talimat kümeleridir. Bir ajanı geçiş veya kurulum sürecinde manuel olarak yönlendirmek yerine, bir yetenek yüklersiniz ve işi ajanın halletmesine izin verirsiniz.

Kodlama ajanınız eklentileri destekliyorsa, <.localized_link href="/guides/features/agentic-coding/plugins">Tuist eklentileri</.localized_link> bu yetenekleri ve barındırılan Model Context Protocol sunucusunu birlikte yükler.

## Kullanılabilir yetenekler

| Yetenek | Açıklama |
| --- | --- |
| `migrate` | Mevcut Xcode projelerini derleme ve çalıştırma doğrulaması, harici bağımlılık eşlemesi ve geçiş kontrol listeleriyle Tuist tarafından oluşturulan çalışma alanlarına geçirir. |
| `generated-projects` | Tuist tarafından oluşturulan çalışma alanlarında günlük çalışmaları yönlendirir: oluşturma, derleme/test komutları ve derlenebilir klasörler. |
| `fix-flaky-tests` | Tuist test içgörülerinden hata kalıplarını analiz ederek, kök nedenleri belirleyerek ve hedefli düzeltmeler uygulayarak kararsız testleri düzeltir. |
| `debug-generated-project` | Senaryoyu yeniden oluşturarak, gerektiğinde Tuist'i kaynaktan derleyerek ve bunun bir hata, yanlış yapılandırma veya ekip girdisi gerektiren bir durum olup olmadığını değerlendirerek Tuist tarafından oluşturulan projelerdeki sorunları ayıklar. |
| `compare-gradle-builds` | Süre gerilemelerini, önbellek değişikliklerini ve görev sonucu farklılıklarını belirlemek için iki Gradle derleme çalıştırmasını karşılaştırır. Derleme kimlikleri, pano URL'leri veya dal adlarıyla çağrılabilir. |

## Kurulum {#installation}

Tuist yeteneklerini yüklemenin önerilen yolu, [`skills`](https://github.com/vercel-labs/skills) CLI'dır. Kodlama ajanlarınızı otomatik olarak algılar ve `SKILL.md` dosyaları doğru konuma yerleştirir.

### Tüm yetenekleri yükle

```bash
npx skills add tuist/agent-skills
```

Etkileşimli istem, hangi yeteneklerin ve ajanlar için yükleneceğini seçmenizi sağlar.

### Belirli bir yeteneği yükle

```bash
npx skills add tuist/agent-skills --skill migrate
```

### Belirli bir ajan için yükle

```bash
npx skills add tuist/agent-skills -a claude-code
```

### Genel olarak yükle

Tüm projelerde kullanılabilir olmaları için yetenekleri ev dizininize yüklemek üzere `-g` bayrağını ekleyin:

```bash
npx skills add tuist/agent-skills -g
```

### Yetenekleri güncelle

```bash
npx skills update
```

### Etkileşimsiz (CI)

```bash
npx skills add tuist/agent-skills --all -y
```

### Manuel kurulum {#manual}

Eğer `skills` CLI'ı kullanmak istemezseniz, `SKILL.md` dosyalarını doğrudan indirebilirsiniz. İstediğiniz yetenek için değişkenleri ayarlayın ve ajanınız için `curl` komutunu çalıştırın:

```bash
SKILL_NAME=tuist-migrate          # or tuist-generated-projects
SKILL_URL=https://tuist.dev/skills/migrate/SKILL.md  # or .../generated-projects/SKILL.md
```

::: code-group

```bash [Claude Code]
mkdir -p .claude/skills/$SKILL_NAME
curl -o .claude/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Codex]
mkdir -p .codex/skills/$SKILL_NAME
curl -o .codex/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [Amp]
mkdir -p .agents/skills/$SKILL_NAME
curl -o .agents/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

```bash [OpenCode]
mkdir -p .opencode/skills/$SKILL_NAME
curl -o .opencode/skills/$SKILL_NAME/SKILL.md $SKILL_URL
```

:::
