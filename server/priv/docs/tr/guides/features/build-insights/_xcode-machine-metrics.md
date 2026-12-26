## Makine metrikleri {#machine-metrics}

Derleme içgörüleri, derleme sırasında yakalanan makine düzeyindeki performans metriklerini (CPU, bellek, ağ ve disk kullanımı) içerebilir. Bunu etkinleştirmek için sistem metriklerini sürekli olarak örnekleyen hafif bir arka plan süreci kurun:

```bash
tuist setup insights
```

Bu, arka planda metrikleri örnekleyen yerel bir süreç çalıştırır. Veriler otomatik olarak `tuist inspect build` alınır ve derleme raporuyla birlikte yüklenir.

Disk metrikleri okuma/yazma etkinliğini ve uyumlu bir CLI ile sunucu kullanıldığında macOS sistem Veri birimindeki toplam ve kullanılabilir alanı (",") içerir. Kullanılabilir alana silinebilir alan dahil değildir. Disk alanı grafiği, yalnızca yükleme anında değil, derleme süreci boyunca kullanılan alanı (toplam eksi kullanılabilir) toplam kapasite ile birlikte gösterir. Checkout veya DerivedData için kullanılan ayrı harici birimleri ölçmez.`/System/Volumes/Data`CLI'ı yükselttikten sonra, mevcut örnekleyiciyi şu komutla yeniden başlatın:

ardından `tuist teardown insights` . Derleme sırasında örneklemenin çalışıyor olması gerekir; eski raporlarda ve başarısız ölçümlerde disk alanı değerleri bulunmaz ve sıfır olarak gösterilmezler. Disk alanı örnekleri, mevcut 90 günlük makine metrikleri saklama süresine tabidir. `tuist setup insights`!TIP

> [CI]
> **Çalıştır**
>
> CI makinelerinizde, makine metriklerini orada da yakalamak için derlemeden önce. `tuist setup insights` Makine metriklerini toplamayı durdurmak için şunu çalıştırın:

Bu işlem, sürecin LaunchAgent'ını devre dışı bırakır, plist dosyasını kaldırır ve örneklenen metrikleri ile süreç günlüklerini

```bash
tuist teardown insights
```

, böylece arka planda çalışan hiçbir şey kalmaz. `~/.local/state`konumundan siler
