---
{
  "title": "HTTP proxy",
  "titleTemplate": ":title | Entegrasyonlar | Kılavuzlar | Tuist",
  "description": "HTTPS_PROXY veya HTTP_PROXY ayarlandığında Tuist'in HTTP trafiğini kurumsal bir proxy üzerinden nasıl yönlendirdiğini öğrenin."
}
---
# HTTP proxy {#http-proxy}

Ortamda `HTTPS_PROXY` veya `HTTP_PROXY` ayarlandığında, Tuist yönettiği HTTP bağlantılarını otomatik olarak bu proxy üzerinden yönlendirir. Bu durum, herhangi bir ek yapılandırma gerektirmeden hem Tuist CLI hem de Tuist Gradle eklentisi için geçerlidir.

Bu davranış `curl`, `git`

##  ve çoğu geliştirici aracıyla aynı kuralı izler, bu nedenle bu değişkenleri diğer araçlar için zaten ayarlayan herhangi bir ortam Tuist ile sorunsuz çalışır. {#what-is-proxied}

Proxy üzerinden yönlendirilenler

- Yalnızca Tuist'in sahip olduğu HTTP istemcileri proxy üzerinden yönlendirilir:
- önbellek, önizlemeler, analitik ve Registry uç noktaları,

##  ve Gradle eklentisinin Tuist hizmetlerine (uzak derleme önbelleği, derleme içgörüleri, test içgörüleri, test karantinası, test parçalama) yaptığı çağrılar. {#variable-lookup-order}

Değişken arama sırası

1. `HTTPS_PROXY`
2. `https_proxy`
3. `HTTP_PROXY`
4. `http_proxy`

Değer, `http://proxy.corp:8080` gibi bir URL olmalıdır. Satır içi kimlik bilgileri (`http://user:password@proxy.corp:8080`) dikkate alınır.
