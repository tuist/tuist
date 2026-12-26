---
{
  "title": "Proxy HTTP",
  "titleTemplate": ":title | Integraciones | Guías | Tuist",
  "description": "Aprende cómo Tuist enruta su tráfico HTTP a través de un proxy corporativo cuando se establece HTTPS_PROXY o HTTP_PROXY."
}
---
# Proxy HTTP {#http-proxy}

Cuando se establece `HTTPS_PROXY` o `HTTP_PROXY` en el entorno, Tuist enruta automáticamente las conexiones HTTP que gestiona a través de ese proxy. Esto se aplica tanto a la CLI de Tuist como al plugin de Gradle de Tuist, sin necesidad de configuración adicional.

Este comportamiento coincide con la convención utilizada por `curl`, `git` y la mayoría de las herramientas de desarrollo, por lo que cualquier entorno que ya establezca estas variables para otras herramientas funciona con Tuist de forma inmediata.

## Qué se enruta a través del proxy {#what-is-proxied}

Solo los clientes HTTP que posee Tuist se enrutan a través del proxy:

- los endpoints de caché, previsualizaciones, analíticas y registro,
- y las llamadas que el plugin de Gradle realiza a los servicios de Tuist (caché de compilación remota, análisis de compilaciones, análisis de tests, cuarentena de tests, fragmentación de tests).

## Orden de búsqueda de variables {#variable-lookup-order}

Tuist lee el primer valor no vacío en este orden:

1. `HTTPS_PROXY`
2. `https_proxy`
3. `HTTP_PROXY`
4. `http_proxy`

El valor debe ser una URL como `http://proxy.corp:8080`. Se respetan las credenciales en línea (`http://user:password@proxy.corp:8080`).
