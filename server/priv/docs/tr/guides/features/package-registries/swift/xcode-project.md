---
{
  "title": "Xcode projesi",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "Tuist Registry'yi bir Xcode projesinde nasıl kullanacağınızı öğrenin."
}
---
# Xcode projesi {#xcode-project}

Xcode projenizde Registry'yi kullanarak paket eklemek için varsayılan Xcode arayüzünü kullanın. Xcode'daki `Package Dependencies` sekmesinde `+` düğmesine tıklayarak Registry'deki paketleri arayabilirsiniz. Paket Registry'de mevcutsa, sağ üstte `tuist.dev` Registry'sini göreceksiniz:

![Paket bağımlılıkları ekleme](/images/guides/features/build/registry/registry-add-package.png)

## Kaynak kontrol paketlerini çözme {#resolving-source-control-packages}

Kaynak kontrol URL'si ile bildirilen paketler, eklediğiniz paketlerin geçişken bağımlılıkları gibi, varsayılan olarak kaynak kontrolden çözülür. `tuist registry setup`, aşağıdaki kullanıcı varsayılanını yazarak Xcode'u bunları bunun yerine Registry'den çözecek şekilde yapılandırır:

```bash
defaults write com.apple.dt.Xcode IDEPackageDependencySCMToRegistryTransformation useRegistryIdentityAndSources
```

Xcode daha sonra, Registry eşdeğeri mevcut olduğunda bir kaynak kontrol paketini Registry'den çözer ve mevcut olmadığında kaynak kontrole geri döner.

> [!NOTE]
> Bu, makine bazında bir Xcode tercihidir ve bir proje ayarı değildir, bu nedenle Registry yapılandırma dosyasını commitlemek onu ekibinizin geri kalanıyla paylaşmaz. Her geliştiricinin kendi makinesinde `tuist registry setup` komutunu bir kez çalıştırması gerekir. Tercih daha sonra o makinedeki tüm Xcode projeleri için geçerli olur.
