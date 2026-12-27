---
{
  "title": "Análisis de paquetes",
  "titleTemplate": ":title · Funcionalidades · Guías · Tuist",
  "description": "Haz un seguimiento del tamaño de los paquetes de iOS y Android, detecta regresiones antes de publicar y mantén tu app ligera con Análisis de paquetes de Tuist."
}
---
# Análisis de paquetes {#bundle-insights}

A medida que añades más funcionalidades a tu app, el tamaño del paquete no para de crecer. Parte de ese crecimiento es inevitable, pero gran parte no lo es: los recursos duplicados, los símbolos sin usar y el espacio desperdiciado específico de cada plataforma se van acumulando. Análisis de paquetes de Tuist es compatible tanto con **Apple** y **Android** paquetes, y te ofrece herramientas y análisis para ayudarte a mantener el tamaño de tu app reducido, además de hacer un seguimiento de la tendencia a lo largo del tiempo.

Usa <.localized_link href="/guides/features/automations#project-regressions">Automatizaciones</.localized_link> para notificar a tu equipo cuando aumente el tamaño de instalación o descarga en tu rama de lanzamiento.

<.home_cards>
  <.home_card
    title="Apple"
    details="Analyze .ipa, .xcarchive, and .app bundles for iOS, macOS, watchOS, and tvOS apps."
    link="/guides/features/bundle-insights/apple"
    supported_for="apple"
/>
  <.home_card
    title="Android"
    details="Analyze .aab and .apk bundles for Android apps."
    link="/guides/features/bundle-insights/android"
    supported_for="android"
/>
</.home_cards>
