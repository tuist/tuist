---
{
  "title": "პრევიუების გაშვება macOS-ის აპით",
  "titleTemplate": ":title · პრევიუები · Tuist",
  "description": "გამოიყენეთ Tuist-ის macOS-ის მენიუს ზოლის აპი მოწყობილობებსა და სიმულატორებზე თავსებადი Apple-ის პრევიუების გასაშვებად."
}
---
# პრევიუების გაშვება macOS-ის აპით

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

Apple-ის პრევიუებისთვის, Tuist-ის macOS-ის მენიუს ზოლის აპი წარმოადგენს CLI-ს ალტერნატივას, მიუხედავად იმისა, ბილდი Xcode-დან, Bazel-დან თუ Struo-დან მოდის. გამოქვეყნების სამუშაო პროცესის ხელმოწერისა და დაშვების მოთხოვნები კვლავ ძალაში რჩება.

## ინსტალაცია {#install}

[გადმოწერეთ აპი](https://tuist.dev/download) ან დააინსტალირეთ `brew install --cask tuist/tuist/tuist`-ით.

## ბილდის გაშვება {#run-a-build}

აირჩიეთ თავსებადი მოწყობილობა ან სიმულატორი მენიუს ზოლის აპში, შემდეგ კი დააჭირეთ **Run** პრევიუს გვერდზე.

macOS-ის აპი თავდაპირველად ითხოვს თითოეული აპის უახლეს თავსებად პრევიუს. ძველ სერვერებზე, რომლებიც პლატფორმის ფილტრების გამოყენებამდე ცალკეულ აპებს ირჩევენ, ის გადადის დაგვერდებულ ისტორიაზე, ყოველგვარი ისეთი ლიმიტის გარეშე, რომელსაც შეუძლია ხელმისაწვდომი ბილდის დამალვა.

წვდომისა და ორგანიზებისთვის, იხილეთ <.localized_link href="/guides/features/previews#visibility">ხილვადობა და ტრეკები</.localized_link>.
