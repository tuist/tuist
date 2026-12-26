## ბილდის ინსაითები CI-ში {#continuous-integration}

CI-ში ბილდის ინსაითების მისაღებად, დარწმუნდით, რომ CI არის <.localized_link href="/guides/server/authentication#continuous-integration">ავთენტიფიცირებული</.localized_link>.

Xcodebuild-ზე დაფუძნებული CI-სთვის საჭიროა:
- გამოიყენეთ <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> გამოძახებისას `xcodebuild` მოქმედებებს.
- დაამატეთ `-resultBundlePath` თქვენს `xcodebuild` ბრძანებას.

მის გარეშე `-resultBundlePath`, საჭირო აქტივობების ლოგები და შედეგების ბანდლები არ გენერირდება და `tuist inspect build` ვერ მოხდება ბილდის ანალიზი.
