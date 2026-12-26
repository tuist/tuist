### Karşılaştırmayı ayarlayın {#tune}

Kenar yumuşatma gibi küçük render farklarını tolere etmek için bir önizlemeye fark eşiği verin: görüntü değişmiş sayılmadan önce farklılık gösterebilecek piksellerin 0 ile 1 arasındaki oranı.

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

Önizlemeleri hariç tutmak için `PreviewSnapshotTestCase` alt sınıfınızda `includes(_:)` metodunu geçersiz kılın.

### Seçenekler {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`): CI'da yüklemeleri kapatır.
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`): görüntülerin ait olduğu küme. Varsayılan olarak şemadır.
