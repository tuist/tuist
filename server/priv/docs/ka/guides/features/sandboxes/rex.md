---
{
  "title": "Rex",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "გააღეთ Tuist-ის Mac და Linux სენდბოქსები, ასევე ცოცხალი iOS სიმულატორი Rex-ის პანელში, თქვენი კოდის აგენტის გვერდით."
}
---
# Rex {#rex}

გააღეთ Tuist-ის <.localized_link href="/guides/features/sandboxes">სენდბოქსი</.localized_link> პანელში [Rex](https://www.superlogical.com/rex) ტერმინალი, თქვენი კოდის აგენტის გვერდით: Mac-ის შელი Xcode-ით, Linux-ის შელი ან ცოცხალი iOS სიმულატორი, რომელშიც შეგიძლიათ შეეხოთ და აკრიფოთ.

## ინსტალაცია {#install}

გესაჭიროებათ Rex, Node.js 22.19 ან უფრო ახალი ვერსია და <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>, რომელშიც შესული ხართ `tuist auth login` ბრძანებით. შემდეგ გაუშვით:

```bash
curl -fsSL https://raw.githubusercontent.com/tuist/tuist/main/rex/install.sh | sh
```

ინსტალატორი ამატებს `@tuist/rex` პაკეტს, ერთ ხაზს თქვენი Rex-ის `init.lua` ფაილში და უნარს, რომელიც თქვენს აგენტს ასწავლის მის გამოყენებას.

## პანელის გახსნა {#open}

დააჭირეთ <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key>-ს, შემდეგ <.shortcut_key size="small">O</.shortcut_key>-ს და აირჩიეთ Mac, Linux მანქანა ან სიმულატორი. <.shortcut_key size="small">⇧</.shortcut_key><.shortcut_key size="small">⌘</.shortcut_key><.shortcut_key size="small">U</.shortcut_key> შემდეგ <.shortcut_key size="small">M</.shortcut_key>, <.shortcut_key size="small">L</.shortcut_key> ან <.shortcut_key size="small">S</.shortcut_key> პირდაპირ გახსნის მას.

სიმულატორის პანელში, დააწკაპუნეთ შეხებისთვის, გადაათრიეთ სვაიპისთვის, დააჭირეთ <.shortcut_key size="small">I</.shortcut_key> ასაკრეფად (<.shortcut_key size="small">Esc</.shortcut_key> აჩერებს), <.shortcut_key size="small">H</.shortcut_key> Home-ისთვის და <.shortcut_key size="small">Q</.shortcut_key> დასახურად. ის განახლდება წამში დაახლოებით ოთხჯერ.

თქვენს აგენტს შეუძლია გახსნას იგივე პანელები `tuist-rex open mac` და `tuist-rex open sim` ბრძანებებით.

## პაუზა {#pausing}

როდესაც დახურავთ ბოლო პანელს, რომელიც იყენებს სენდბოქსს, პლაგინი აყენებს მას პაუზაზე და ინახავს მის ფაილებს. შემდეგი პანელი განაახლებს მუშაობას. გაუშვით `tuist-rex pause` ყველას ახლავე პაუზაზე დასაყენებლად, ან `tuist-rex delete <id>` ერთის წასაშლელად.
