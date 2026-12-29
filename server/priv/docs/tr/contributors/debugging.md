---
{
  "title": "Hata Ayıklama",
  "titleTemplate": ":title · Katkıda Bulunanlar · Tuist",
  "description": "Tuist'teki sorunları hata ayıklamak için kodlama ajanlarını ve yerel çalıştırmaları kullanın."
}
---
# Hata Ayıklama {#debugging}

Açık kaynak olmak pratik bir avantajdır: kod kullanılabilir, yerel olarak çalıştırabilirsiniz ve soruları daha hızlı yanıtlamak ve kod tabanındaki olası hataları ayıklamak için kodlama ajanlarını kullanabilirsiniz.

Hata ayıklarken eksik veya tamamlanmamış belgeler bulursanız, şu yoldaki İngilizce belgeleri güncelleyin `server/priv/docs/en` ve bir PR açın.

## CI'da iş parçacığı dökümlerini yakalayın {#thread-dump-ci}

CLI aralıklı olarak yanıt vermediğinde, süreci durdurmadan bir iş parçacığı dökümü yakalayabilirsiniz. Sinyal işleyiciyi etkinleştirin ve `SIGUSR1` sinyalini çalışan `tuist` sürece gönderin.

```bash
export TUIST_THREAD_DUMP_SIGNAL=1
export TUIST_THREAD_DUMP_SAMPLE=1 # macOS only, captures all threads via /usr/bin/sample
tuist generate &
TUIST_PID=$!
sleep 600
kill -USR1 "$TUIST_PID"
wait "$TUIST_PID"
```

Eğer `TUIST_THREAD_DUMP_SAMPLE` ayarlanmamışsa, işleyici geçerli iş parçacığı yığınını yazdırır. Çıktı stderr'a yazılır, bu nedenle CI günlüklerinde görünür.

## Kodlama ajanlarını kullanın {#use-coding-agents}

Kodlama ajanları şu durumlarda faydalıdır:

- Bir davranışın nerede uygulandığını bulmak için kod tabanını tarama.
- Sorunları yerel olarak yeniden oluşturma ve hızlıca yineleme.
- Kök nedeni bulmak için girdilerin Tuist üzerinden nasıl aktığını izleme.

Yapabildiğiniz en küçük yeniden üretimi paylaşın ve ajanı belirli bileşene (CLI, sunucu, önbellek, belgeler veya kılavuz) yönlendirin. Kapsam ne kadar odaklanmışsa, hata ayıklama süreci o kadar hızlı ve doğru olur.

### Sıkça İhtiyaç Duyulan İstemler (FNP) {#frequently-needed-prompts}

#### Beklenmeyen proje oluşturma {#unexpected-project-generation}

Proje oluşturma beklediğimden farklı bir sonuç veriyor. Tuist CLI'ı şu yoldaki projeme karşı çalıştırın `/path/to/project` bunun neden olduğunu anlamak için. Oluşturucu hattını izleyin ve çıktıdan sorumlu kod yollarını işaret edin.

#### Oluşturulan projelerde yeniden üretilebilir hata {#reproducible-bug-in-generated-projects}

Bu, oluşturulan projelerde bir hata gibi görünüyor. Şu yoldaki yeniden üretilebilir bir proje oluşturun `examples/`, mevcut örnekleri referans alarak. Başarısız olan bir kabul testi ekleyin, şunu kullanarak çalıştırın `xcodebuild` sadece o test seçiliyken, sorunu düzeltin, geçtiğini doğrulamak için testi yeniden çalıştırın ve bir PR açın.
