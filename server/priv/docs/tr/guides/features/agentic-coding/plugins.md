---
{
  "title": "Eklentiler",
  "titleTemplate": ":title · Ajan kodlama · Özellikler · Kılavuzlar · Tuist",
  "description": "Cursor için Tuist eklentisini veya satıcıdan bağımsız Agent Plugins paketini yükleyin."
}
---

# Eklentiler

Tuist, ajan becerilerini ve barındırılan MCP sunucusunu eklenti olarak paketler, böylece ikisini birlikte yükleyebilirsiniz. Kodlama ajanınıza uygun paketi seçin.

## Claude Code

Bu [Tuist Claude Code pazarı](https://github.com/tuist/claude-plugin) Tuist eklentisini şunlarla yüklenmek üzere paketler:

```bash
claude plugin marketplace add tuist/claude-plugin
claude plugin install tuist@tuist-plugins
```

Eklenti, Tuist becerilerini sağlar ve Claude Code'u barındırılan MCP sunucusuna bağlar.

## Cursor

Yükleyin: [Cursor için Tuist eklentisini](https://github.com/tuist/cursor-plugin) şuradan: [Cursor Marketplace](https://cursor.com/marketplace):

1. Açın **Özelleştir** Cursor kenar çubuğunda.
2. Arayın: **Tuist**.
3. Seçin **Yükle**, ve ardından onu geçerli proje için mi yoksa kullanıcı hesabınız için mi yükleyeceğinizi seçin.

Ayrıca `/add-plugin` Cursor'da yazarak aynı kurulum akışını açabilirsiniz. Eklenti, Tuist becerilerini sağlar ve Cursor'ı barındırılan MCP sunucusuna bağlar.

Kuruluşunuz Cursor pazarlarını yönetiyorsa, `https://github.com/tuist/cursor-plugin` şuradan **Settings → Plugins → Team Marketplaces → Import Marketplace** yolunu izleyerek önce içe aktarın.

## Diğer kodlama ajanları

Bu [Tuist Agent Plugin](https://github.com/tuist/agent-plugin) açık ve satıcıdan bağımsız [Agent Plugins](https://agent-plugins.org/) standardını takip eder. Uyumlu bir istemciyi depoya yönlendirin ve o istemcinin eklenti dizinlerini yükleme veya başvurma talimatlarını izleyin:

```bash
git clone https://github.com/tuist/agent-plugin.git
```

Tuist becerilerini yükler ve `https://tuist.dev/mcp` uzak MCP sunucusu olarak kaydeder. Agent Plugins'i henüz desteklemeyen istemciler için <.localized_link href="/guides/features/agentic-coding/skills">becerilerini</.localized_link> yükleyin veya <.localized_link href="/guides/features/agentic-coding/mcp">MCP sunucusunu</.localized_link> ayrı olarak yapılandırın.

## Kimlik Doğrulama

Çoğu yetenek Tuist komut satırı arayüzünü kullanır, bu nedenle bir ajandan proje verilerinize erişmesini istemeden önce kimlik doğrulamasını bir kez yapın:

```bash
tuist auth login
```

Barındırılan MCP sunucusu gerektiğinde kendi oturum açma işlemini ister. Bakınız <.localized_link href="/guides/features/agentic-coding/mcp">MCP kılavuzu</.localized_link> istemciye özel kurulum ve kimlik doğrulama ayrıntıları için.
