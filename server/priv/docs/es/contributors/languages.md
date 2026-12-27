---
{
  "title": "Idiomas",
  "titleTemplate": ":title · Colaboradores · Tuist",
  "description": "Ayuda a Tuist a admitir nuevos idiomas y a mejorar su contexto de localización."
}
---
# Idiomas {#translate}

Los idiomas pueden ser una barrera para la comprensión. Queremos asegurarnos de que Tuist sea accesible para tantas personas como sea posible. Si hablas un idioma que Tuist aún no admite, puedes ayudar a Tuist a hablar ese idioma mejorando el original en inglés y el contexto de localización que [Glossia](https://glossia.ai) utiliza para traducirlo.

Dado que el soporte de idiomas es un esfuerzo continuo, añadimos idiomas a medida que encontramos colaboradores dispuestos a ayudarnos a mantenerlos. Los siguientes idiomas son compatibles actualmente:

- Inglés
- Árabe
- Español
- Japonés
- Georgiano
- Coreano
- Ruso
- Cantonés
- Chino simplificado
- Chino tradicional

> [!TIP]
> **Solicitar un nuevo idioma**
>
> Si crees que Tuist se beneficiaría de admitir un nuevo idioma, por favor crea un nuevo [tema en el foro de la comunidad](https://community.tuist.io/c/general/4) para discutirlo con la comunidad.


## Cómo ayudar {#how-to-translate}

El soporte de idiomas de Tuist se gestiona desde el repositorio. Los colaboradores actualizan el original en inglés y el contexto de traducción, y [Glossia](https://glossia.ai) genera los archivos localizados automáticamente.

El flujo de trabajo es el siguiente:

1. Actualiza el contenido del texto original en inglés.
2. Actualiza el `L10N.md` contexto relevante si los traductores necesitan más orientación.
3. Abre una pull request con esos cambios en el texto original.
4. Una vez que los cambios se integren en `main`,

> [, Glossia traduce lo que ha cambiado y mantiene abierta una pull request de traducción con los archivos localizados actualizados.]
> **!WARNING**
>
> No modifiques el contenido localizado generado


## No edites el contenido localizado generado directamente. En su lugar, actualiza el texto original en inglés y el contexto del idioma. {#l10n-md-structure}

`L10N.md` los archivos definen el contexto que Glossia utiliza al traducir. La forma más sencilla de entenderlos es como instrucciones de idioma con un alcance específico que pueden ubicarse en distintos niveles de directorios.

 definen el contexto que Glossia utiliza al traducir. La forma más sencilla de entenderlos es como instrucciones de idioma con un alcance definido que pueden ubicarse en distintos niveles de directorio.

```text
.
|-- L10N.md
|-- server
|   |-- L10N.md
|   |-- L10N
|   |   `-- es.md
|   `-- priv
|       `-- gettext
|           `-- marketing.pot
```


## Por ejemplo: {#directory-context}

Glossia recorre desde la raíz del repositorio hasta el directorio que se está traduciendo y combina cada `L10N.md` archivo que encuentra en esa ruta.

En el ejemplo anterior:

- `L10N.md` se aplica globalmente.
- `server/L10N.md` añade contexto específico del servidor.
- `server/L10N/es.md` añade anulaciones exclusivas para el español en esa misma área.

Eso significa que puedes colocar el contexto donde corresponde:

- directrices para todo el repositorio en la raíz
- directrices específicas de un área en un subdirectorio
- guía específica de idioma en `L10N/<locale>.md`
