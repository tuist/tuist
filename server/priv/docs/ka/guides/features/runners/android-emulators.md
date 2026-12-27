---
{
  "title": "Android ემულატორები",
  "titleTemplate": ":title · რანერები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გაუშვით აპარატურულად აჩქარებული Android ემულატორები Tuist-ის Linux რანერებზე და შეინახეთ ემულატორი, მისი სისტემური იმიჯი და ჩატვირთული სნეპშოტი ქეშის ტომზე, რათა ის წამებში ჩაიტვირთოს."
}
---
# Android ემულატორები {#android-emulators}

Linux რანერები ყველა დავალებას აპარატურულად აჩქარებულ ვირტუალიზაციას აწვდიან `/dev/kvm`-ის საშუალებით, ასე რომ x86_64 Android ემულატორები გაეშვება თქვენი ჩვეულებრივი Linux <.localized_link href="/guides/features/runners/profiles">პროფილით</.localized_link>, როგორიცაა `tuist-linux`. მოწყობილობის გამოსაყენებლად არ გჭირდებათ სპეციალური პროფილი, KVM-ის კონფიგურაციის მოქმედება, ნებართვების ცვლილება ან `sudo`.

იმიჯი შეიცავს Android SDK-ს და JDK 21-ს, მაგრამ არ შეიცავს ემულატორს ან სისტემურ იმიჯს. ყოველ დავალებაზე მათი ინსტალაცია დაახლოებით 30 წამს მოითხოვს, ხოლო ცივი ჩატვირთვა კიდევ 13-დან 18 წამამდე. თუ ისინი შენახულია <.localized_link href="/guides/features/runners/cache-volumes">ქეშის ტომზე</.localized_link> ჩატვირთულ სნეპშოტთან ერთად, ჩამოტვირთვის დრო ქრება და ემულატორი დაახლოებით 3 წამში იტვირთება.

## ჩატვირთვის დრო {#start-time}

ეს მონაცემები გაზომილია 16 vCPU / 64 GB Linux რანერზე, API 34 `google_apis` x86_64 იმიჯით, Pixel 6 მოწყობილობით და ქვემოთ მოცემული სკრიპტიდან headless დროშებით. ჩატვირთვის დრო იზომება მანამ, სანამ `sys.boot_completed` არ გახდება `1`.

| ნაბიჯი | ახალი დავალება | დავალება ცხელი ტომით |
| --- | --- | --- |
| ემულატორის ბიბლიოთეკები (`apt-get`) | დაახლოებით 3 წმ | დაახლოებით 3 წმ |
| ემულატორისა და სისტემური იმიჯის ჩამოტვირთვა | დაახლოებით 31 წმ | არა |
| ჩატვირთვა | 13–18 წმ ცივი ჩატვირთვა, შემდეგ სკრიპტი ინახავს სნეპშოტს | 2.5–3.1 წმ სნეპშოტიდან |

`aosp_atd` იმიჯი ჩამოიტვირთება დაახლოებით 21 წამში და ცივად იტვირთება 12-დან 13 წამამდე. ერთ რანერზე შენახული სნეპშოტი იტვირთება იგივე კონფიგურაციის სხვა რანერებზე.

## გაშვების სკრიპტი {#the-start-script}

შეინახეთ ეს სკრიპტი თქვენს რეპოზიტორიაში, მაგალითად, როგორც `scripts/start-emulator.sh`. ის აყენებს იმას, რაც ტომს ჯერ არ აქვს, ქმნის მოწყობილობას პირველი გამოყენებისას, უშვებს ემულატორს `booted` სნეპშოტიდან და ინახავს ამ სნეპშოტს, თუ ის არ არსებობს. ემულატორი ფონურ რეჟიმში მუშაობას აგრძელებს შემდეგი ნაბიჯებისთვის.

```bash
#!/usr/bin/env bash
set -euo pipefail

SDK="$HOME/android-sdk"                     # on the cache volume
export ANDROID_AVD_HOME="$HOME/android-avd" # on the cache volume
IMAGE="system-images;android-34;google_apis;x86_64"
AVD="ci-api34"  # rename it when you change IMAGE or the device, to save a new snapshot

test -w /dev/kvm

sudo apt-get update -qq
sudo apt-get install -y -qq --no-install-recommends \
  libx11-6 libx11-xcb1 libxext6 libxrender1 libxkbfile1 libxcomposite1 \
  libxcursor1 libxdamage1 libxfixes3 libxi6 libxrandr2 libxtst6 \
  libpulse0 libgl1 libnss3 libasound2t64

# Install into the volume's own SDK root only when something is missing, so the
# emulator version, and with it the saved snapshot, stays the same between jobs.
if [ ! -x "$SDK/emulator/emulator" ] || [ ! -d "$SDK/system-images/android-34/google_apis/x86_64" ]; then
  { yes || true; } | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$SDK" \
    "cmdline-tools;latest" emulator platform-tools "$IMAGE" >/dev/null
fi

export ANDROID_HOME="$SDK" ANDROID_SDK_ROOT="$SDK"
ADB="$SDK/platform-tools/adb"
mkdir -p "$ANDROID_AVD_HOME"
rm -f "$ANDROID_AVD_HOME/$AVD.avd"/*.lock
if [ ! -d "$ANDROID_AVD_HOME/$AVD.avd" ]; then
  echo no | "$SDK/cmdline-tools/latest/bin/avdmanager" create avd -n "$AVD" -k "$IMAGE" -d pixel_6 >/dev/null
fi

nohup "$SDK/emulator/emulator" -avd "$AVD" -snapshot booted -no-snapshot-save \
  -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect >/tmp/emulator.log 2>&1 &

"$ADB" wait-for-device
until [ "$("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do sleep 1; done

for setting in window_animation_scale transition_animation_scale animator_duration_scale; do
  "$ADB" shell settings put global "$setting" 0
done
"$ADB" emu avd snapshot list | grep -q booted || "$ADB" emu avd snapshot save booted
```

სკრიპტი ცვლის `ANDROID_HOME`-ს მხოლოდ საკუთარი თავისთვის. მომდევნო ნაბიჯები ინახავენ იმიჯის SDK-ს, რომელიც შეიცავს პლატფორმებს და build-tools-ს, რომელსაც Gradle იყენებს. სკრიპტი უშვებს `avdmanager`-ს ტომის `cmdline-tools`-იდან, რადგან იმიჯის ასლი უგულებელყოფს `ANDROID_HOME`-ს და ეძებს სისტემურ იმიჯებს იმიჯის SDK-ში.

დაამაგრეთ SDK-ს ფესვოვანი და მოწყობილობის დირექტორიები, არა ის დირექტორიები, რომლებსაც `sdkmanager` მათ შიგნით ქმნის. `sdkmanager` შლის ფაილებს დროებით დირექტორიაში და შემდეგ გადაარქმევს მას სამუშაო ადგილას, რაც მონტირების წერტილზე იწვევს შეცდომას "Device or resource busy".

## რეცეპტები {#recipes}

მიამაგრეთ ტომი სკრიპტის გაშვებამდე, გაუშვით ემულატორი, გაუშვით თქვენი ტესტები და ბოლოს შეაჩერეთ ემულატორი, რათა მისი დაბლოკვის ფაილები არ შეინახოს ტომთან ერთად.

::: code-group

```yaml [GitHub Actions]
jobs:
  instrumented-tests:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: android-emulator
          path: |
            ~/android-sdk
            ~/android-avd
          size: 15gb
      - run: bash scripts/start-emulator.sh
      - run: ./gradlew connectedDebugAndroidTest
      - if: always()
        run: ~/android-sdk/platform-tools/adb emu kill || true
```

```yaml [Bitrise]
workflows:
  instrumented-tests:
    steps:
      - git-clone@8: {}
      - git::https://github.com/tuist/cache-volume-bitrise.git@v1:
          title: Android emulator cache volume
          inputs:
            - key: android-emulator
            - paths: |-
                $HOME/android-sdk
                $HOME/android-avd
            - size: 15gb
      - script@1:
          title: Start emulator
          inputs:
            - content: bash scripts/start-emulator.sh
      - script@1:
          title: Instrumented tests
          inputs:
            - content: ./gradlew connectedDebugAndroidTest
      - script@1:
          title: Stop emulator
          is_always_run: true
          inputs:
            - content: $HOME/android-sdk/platform-tools/adb emu kill || true
```
<!-- -->
:::

შეცვალეთ ტესტის დავალება თქვენი საკუთარი დავალებით. აირჩიეთ რანერის კონფიგურაცია საკმარისი მეხსიერებით Gradle-ისა და ემულატორისთვის ერთად; ისინი იყოფენ დავალების CPU-სა და მეხსიერებას.

## არა ყველა დავალება იწყება ცხელი ტომით {#not-every-job-starts-warm}

- **მხოლოდ ზოგიერთი დავალება ინახავს ცვლილებებს.** ტომი ინახავს წარმატებული დავალებების ცვლილებებს, რომლებსაც აქვთ შენახვის ნებართვა; იხილეთ <.localized_link href="/guides/features/runners/cache-volumes#saving-changes">ცვლილებების შენახვა</.localized_link>. Bitrise-ზე, მხოლოდ წარმატებული ბრენჩის ბილდები ინახება, არასდროს pull request ან tag ბილდები. Bitrise არ ეუბნება Tuist-ს თქვენს ნაგულისხმევ ბრენჩს, ამიტომ პროფილმა, რომელიც ინახავს მხოლოდ ნაგულისხმევი ბრენჩიდან, ასევე უნდა ჩამოთვალოს ის სახელით.
- **გაუშვით ერთი ბილდი გაზომვამდე.** პირველი ბილდი აყენებს ყველაფერს და ინახავს სნეპშოტს. მისი ტომი ხელმისაწვდომია სხვა რანერებისთვის დასრულებიდან რამდენიმე წუთში.
- **მოულოდნელმა ნაკადებმა შეიძლება ცივად დაიწყონ.** დავალება, რომელიც ხვდება რანერზე ტომის ასლის გარეშე, იწყება ცარიელი ტომით და ასრულებს სრულ ინსტალაციასა და ცივ ჩატვირთვას.
- **სნეპშოტი ეკუთვნის მის ემულატორს, იმიჯს, მოწყობილობასა და CPU-ს.** როცა ის არ იტვირთება, ემულატორი ცივად იტვირთება და სკრიპტი ინახავს ძველ სნეპშოტს. გადაარქმევით `AVD`-ს სკრიპტში მათი რომელიმეს ცვლილების შემდეგ, რათა შეინახოს ახალი მოწყობილობა და სნეპშოტი.

## Gradle Managed Devices {#gradle-managed-devices}

Gradle Managed Devices ასევე მუშაობს: Gradle თვითონ ჩამოტვირთავს სისტემურ იმიჯს, ქმნის და ტვირთავს მოწყობილობას. ჯერ დააყენეთ ემულატორის ბიბლიოთეკები სკრიპტიდან და დარწმუნდით, რომ `/dev/kvm` ჩაწერადია, რაც ასეა ყველა Linux პროფილზე. Gradle ინახავს ამ მოწყობილობებს `~/.android/avd/gradle-managed` დირექტორიაში; ჩვენ არ გაგვიზომია ისინი ქეშის ტომზე.

ემულატორები იყენებენ ჩადებულ ვირტუალიზაციას, ამიტომ მათი დროის მაჩვენებლები შეიძლება განსხვავდებოდეს ფიზიკური Android მოწყობილობისგან. მოეკიდეთ ემულატორის ბენჩმარკებს, როგორც CI გარემოს გაზომვებს.
