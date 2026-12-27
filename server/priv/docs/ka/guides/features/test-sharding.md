---
{
  "title": "ტესტების შარდირება",
  "titleTemplate": ":title · ფუნქციები · გზამკვლევები · Tuist",
  "description": "განანაწილეთ ტესტები რამდენიმე CI რანერზე Tuist Test Sharding-ის საშუალებით, რათა დააჩქაროთ თქვენი ტესტების ნაკრები."
}
---
# ტესტების შარდირება {#test-sharding}

თანამედროვე CI ჰოსტები გთავაზობთ მრავალბირთულიან გარემოს, რომელიც ტესტების გარკვეული დოზით პარალელიზების საშუალებას იძლევა. თუმცა, არსებობს სცენარები, როდესაც ერთი ჰოსტის შესაძლებლობებს უნდა გასცდეთ - მაგალითად, როდესაც შეზღუდული ხართ ერთდროულად გაშვებადი სიმულატორების რაოდენობით, ან როდესაც თქვენი ტესტების ნაკრები უბრალოდ აღემატება ერთი მანქანის შესაძლებლობებს.

ამ შემთხვევებში, საჭიროა სისტემა, რომელიც გაანაწილებს ტესტებს რამდენიმე CI რანერზე და შეაჯამებს შედეგებს ერთიან ხედში. სწორედ ამას აკეთებს ტესტების შარდირება.

Tuist იყენებს ტესტების შესრულების ისტორიულ მონაცემებს, რათა ჭკვიანურად გაანაწილოს დატვირთვა შარდებს შორის, გამოიყენებს [bin-packing ალგორითმს](https://en.wikipedia.org/wiki/Bin_packing_problem), რათა თითოეული რანერი დაახლოებით ერთსა და იმავე დროს დაასრულოს. ყველა შარდიდან მიღებული შედეგები ავტომატურად თავმოყრილია <.localized_link href="/guides/features/test-insights">Test Insights-ში</.localized_link>, რაც ტესტების ნაკრების ერთიან ხედს გაძლევთ ყველა შარდის მასშტაბით. შარდირება ამცირებს რეალურ დროს, მაგრამ შეიძლება გაზარდოს მანქანის დრო; [ნელი ტესტები](https://tuist.dev/solutions/slow-tests) და [CI ხარჯები](https://tuist.dev/solutions/ci-costs) ხსნიან, როგორ შევაწონოთ ეს ორი.

<.home_cards>
  <.home_card
    title="Xcode"
    details="Shard Xcode tests across parallel CI runners."
    link="/guides/features/test-sharding/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Shard tests in Tuist generated projects across parallel CI runners."
    link="/guides/features/test-sharding/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Shard Gradle tests across parallel CI runners."
    link="/guides/features/test-sharding/gradle"
/>
  <.home_card
    title="Elixir"
    details="Shard the tests of your Elixir project across parallel CI runners."
    link="/guides/features/test-sharding/elixir"
/>
  <.home_card
    title="Rust"
    details="Distribute Cargo test targets across parallel CI workers."
    link="/guides/features/test-sharding/rust"
/>
  <.home_card
    title="Struo"
    details="Distribute discovered Struo test batches across CI workers with a hosted plan and combined results."
    link="/guides/features/test-sharding/struo"
/>
</.home_cards>
