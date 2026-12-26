### Çapraz çalıştırma algılama {#cross-run-detection}

Test tekrarları olmadan bile Tuist, aynı commit, şema ve bildirilen hedef (cihaz adı, platform ve işletim sistemi sürümü) için farklı CI çalıştırmalarındaki sonuçları karşılaştırarak kararsız testleri tespit edebilir. Bir test eşleşen bir CI çalıştırmasında başarılı olup diğerinde başarısız olursa, başarısız olan yürütme kararsız olarak işaretlenir. Bu işlem, hangi sonucun önce ulaştığından bağımsız olarak çalışır.

Aynı test, farklı şemalar veya hedefler arasında tutarlı bir şekilde farklı davranabilir. Örneğin, iOS 26'da başarılı olup iOS 27'de başarısız olması kararsızlık olarak değerlendirilmez. Farklı şemalar, cihazlar, platformlar veya işletim sistemi sürümlerinden gelen sonuçlar birbirini kararsız olarak işaretlemez.

Hedef meta verileri olmayan veya birden fazla hedefi kapsayan çalıştırmalar yalnızca kendi aralarında karşılaştırılır, bu nedenle aralarındaki ortam farklılıkları yine de kararsız olarak bildirilebilir. Tekrar tabanlı algılama geçerliliğini korur.

Bu özellik, tekrarlar tarafından yakalanmayacak kadar tutarlı bir şekilde başarısız olmayan ancak yine de aralıklı CI hatalarına neden olan kararsız testleri tespit etmek için özellikle kullanışlıdır.
