---
{
  "title": "Uyumluluk",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "Tuist sunucusunun eski CLI sürümlerini ne kadar süreyle desteklediği, destek süresinin yükseltmeler için ne anlama geldiği ve bu sürenin dışında kalan sürümlerin durumu."
}
---

# Uyumluluk {#compatibility}

Tuist CLI; önbellek, derleme ve test içgörüleri, Previews ve Registry gibi özellikler için Tuist sunucusuyla iletişim kurar. Sunucu sürekli olarak ve siz CLI'yı yükselttiğiniz zamandan bağımsız olarak dağıtılır; bu nedenle bir sunucu değişikliği çalıştırdığınız CLI sürümünü bozmamalıdır. Bunu garanti etmek için sunucu, tanımlanmış bir pencere boyunca yakın tarihli CLI sürümleriyle uyumlu kalır.

## Destek penceresi {#support-window}

Tuist sunucusu, ... sürümünden itibaren CLI sürümlerini destekler **son 3 ay**. Bu pencere boyunca sunucu geriye dönük uyumluluğu korur: son 3 ayda yayımlanan herhangi bir CLI sunucuya karşı derleme, önbelleğe alma ve test çalıştırma işlemlerini sürdürür; böylece sunucudaki bir değişikliğin iş akışınızı bozması endişesi olmadan CLI'ı kendi programınıza göre yükseltebilirsiniz.

CLI, ... takip eder [semantik versiyonlama](https://semver.org)kurallarına uyar. Son 3 ay içinde yayımlanan herhangi bir sürüm desteklenir.

## Pencere dışında {#outside-the-window}

Destek penceresinden daha eski CLI sürümleri kullanımdan kaldırılmış olarak kabul edilir. Sunucu hâlâ yanıt verir, ancak:

- Daha yeni sunucu tarafı özellikleri bu sürümle çalışmayabilir.
- Sunucu destekli komutlar, yükseltme yapmanızı isteyen bir uyarı yazdırabilir.

Kullanımdan kaldırılmış sürümlerdeki davranış garanti edilmez. Eğer böyle bir sürüm kullanıyorsanız, destek penceresi içindeki bir sürüme yükseltin.

## Sözü nasıl tutuyoruz {#how-we-keep-the-promise}

Geriye dönük uyumluluk varsayılmaz, doğrulanır. Her sunucu dağıtımı, ... karşı otomatik bir kabul testi çalıştırır **destek penceresi içinde kalan en eski CLI sürümüne**, şu anda `{{minimum_supported_cli_version}}`olup önbellek çekme yolunu uçtan uca test eder. Bir değişiklik bu sürümü bozacak olursa, dağıtım üretime ulaşmadan önce engellenir. Bu işlem, en son CLI'ya karşı yapılan testlerle birlikte çalışır; böylece eski istemcilerde oluşan bir gerileme, en yeni istemcide oluşan bir gerilemenin yakalandığı şekilde yakalanır.

## Öneri {#recommendation}

Desteklenen pencere içinde kalmak için CLI'yı en az 3 ayda bir yükseltin. CI'da CLI sürümünü sabitlemek ve düzenli aralıklarla güncellemek, ekibinizi tutarlı ve desteklenen bir sürümde tutar.
