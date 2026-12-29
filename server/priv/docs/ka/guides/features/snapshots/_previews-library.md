### შედარების მორგება {#tune}

მცირე რენდერინგული განსხვავებების, როგორიცაა ანტი-ალიასინგი, დასაშვებად, დააყენეთ preview-სთვის diff ზღვარი: პიქსელების წილი 0-დან 1-მდე, რომელთა განსხვავებაც დასაშვებია, სანამ გამოსახულება შეცვლილად ჩაითვლება.

```swift
import TuistSnapshots

#Preview {
    ProfileView()
        .snapshotDiffThreshold(0.02)
}
```

preview-ების გამოსარიცხად, გადაფარეთ `includes(_:)` თქვენს `PreviewSnapshotTestCase` ქვეკლასში.

### პარამეტრები {#options}

- `--no-snapshots` (`TUIST_TEST_SNAPSHOTS=false`): გამორთავს ატვირთვას CI-ში.
- `--snapshot-set <name>` (`TUIST_TEST_SNAPSHOT_SET`): ნაკრები, რომელსაც გამოსახულებები ეკუთვნის. ნაგულისხმევად არის scheme.
