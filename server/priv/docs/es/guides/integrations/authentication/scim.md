---
{
  "title": "Aprovisionamiento SCIM",
  "titleTemplate": ":title | Autenticación | Integraciones | Guías | Tuist",
  "description": "Aprende a configurar el aprovisionamiento SCIM con Okta o Microsoft Entra ID."
}
---
# sección de Aprovisionamiento SCIM {#scim-provisioning}

Tuist admite el aprovisionamiento SCIM 2.0 para que un proveedor de identidad pueda crear, actualizar y desaprovisionar miembros de la organización automáticamente.

SCIM se configura desde la pestaña **Autenticación** en la configuración de tu organización. El token de SCIM es un token de cuenta propiedad de la organización con alcance para el acceso a SCIM y se muestra solo una vez al generarse.

> [!NOTE]
> SCIM controla la pertenencia y el ciclo de vida. No reemplaza el <.localized_link href="/guides/integrations/authentication/sso">Inicio de sesión único</.localized_link>. Configura SSO por separado si los usuarios aprovisionados también deben iniciar sesión a través de tu proveedor de identidad.

Los usuarios aprovisionados ya son miembros de la organización. Cuando inician sesión con la misma dirección de correo electrónico, esa pertenencia puede establecer la confianza para vincular su identidad del proveedor. El <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">dominio de correo electrónico de inicio de sesión verificado</.localized_link> y la <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">política de inscripción</.localized_link> controlan a los usuarios que aún no han sido aprovisionados o añadidos a la organización.

## Okta {#okta}

Okta utiliza dos aplicaciones separadas para Tuist:

- Una **aplicación web OIDC** para iniciar sesión en Tuist.
- Una **SCIM 2.0 Test App (Header Auth)** para aprovisionar usuarios y grupos en Tuist.

Configura primero el <.localized_link href="/guides/integrations/authentication/sso#okta">SSO de Okta</.localized_link> si los usuarios deben iniciar sesión con Okta, y luego configura el aprovisionamiento SCIM con los siguientes pasos.

### Paso 1: Generar un token SCIM de Tuist {#okta-step-1}

1. En Tuist, navega a la **Autenticación** en la configuración de tu organización.
2. En la **sección de Aprovisionamiento SCIM** , copia la **URL del punto de conexión SCIM**. Debe terminar en `/scim/v2`.
3. Haz clic en **Generar token**.
4. Asigna un nombre al token (por ejemplo, `Okta`).
5. Copia el token generado. Tuist muestra el token solo una vez.

### Paso 2: Añadir la aplicación SCIM de Okta {#okta-step-2}

1. En tu panel de administración de Okta, ve a **Applications > Applications > Browse App Catalog**.
2. Busca y añade **SCIM 2.0 Test App (Header Auth)**.
3. Asígnale un nombre reconocible, como `Tuist SCIM`.
4. Completa la configuración de inicio de sesión para la aplicación de prueba SCIM. Tuist no utiliza esta aplicación para el inicio de sesión; el inicio de sesión se gestiona mediante la aplicación OIDC de la guía de SSO.

### Paso 3: Configurar la integración de la API {#okta-step-3}

1. Abre la **Aprovisionamiento** de la organización de Tuist.
2. En **Settings > Integration**, haz clic en **Configure API Integration** o **Edit**.
3. Marca **Enable API integration**.
4. Pega la **URL del punto de conexión SCIM** de Tuist en el campo **Base URL** de Okta.
5. Pega el token SCIM de Tuist en **API Token** con el prefijo `Bearer `. Por ejemplo, `Bearer tuist_scim_...`. Okta envía este campo como el encabezado `Authorization` y Tuist espera un token bearer.
6. Activa **Import Groups** si quieres que Okta lea los grupos SCIM de Tuist.
7. Haz clic en **Test API Credentials**. Okta debería indicar que la integración se ha verificado correctamente.
8. Haz clic en **Guardar**.

### Paso 4: Habilitar acciones de aprovisionamiento {#okta-step-4}

1. En la pestaña **Aprovisionamiento** , abre **Settings > To App**.
2. Haz clic en **Edit**.
3. Habilita:
   - **Create Users**
   - **Update User Attributes**
   - **Deactivate Users**
4. Haz clic en **Guardar**.

### Paso 5: Asignar usuarios o grupos {#okta-step-5}

1. Abre la **Asignaciones** de la organización de Tuist.
2. Asigna los usuarios o grupos que deben aprovisionarse en Tuist.
3. Asigna los mismos usuarios o grupos a la aplicación OIDC de Okta si también deben poder iniciar sesión con SSO.
4. Revisa la pestaña **Miembros** de Tuist para verificar que los usuarios asignados aparecen en la organización.

Para probar el desaprovisionamiento, desasigna o desactiva un usuario en Okta y verifica que desaparezca de la **Miembros** de la organización de Tuist.

### Asignación de roles {#okta-assigning-roles}

Tuist tiene tres <.localized_link href="/guides/server/accounts-and-projects#roles">roles</.localized_link>: `admin`, `user` y `viewer`. Tuist expone un grupo de SCIM por cada rol: `Tuist Admins`, `Tuist Users` y `Tuist Viewers`. Asigna los grupos de Okta a estos mediante **Group Push**:

1. Elige o crea un grupo de Okta para cada rol que quieras asignar, y asigna esos grupos en la **Asignaciones** de la organización de Tuist.
2. Asegúrate de que **Import Groups** esté habilitado en la integración de la API, luego abre la **Import** pestaña de la app de SCIM y haz clic en **Import Now** para que Okta conozca los grupos de Tuist.
3. Abre la **Push Groups** pestaña de la app de SCIM y haz clic en **Push Groups > Find groups by name**.
4. Selecciona un grupo de Okta, elige **Link Group** como la acción de push, y selecciona el grupo de Tuist correspondiente. Tuist no admite la creación de grupos a través de SCIM, así que vincula a un grupo existente en lugar de crear uno nuevo.
5. Haz clic en **Guardar** y repite el proceso para los roles restantes.

Añadir un usuario a un grupo vinculado le otorga ese rol. Eliminarlo del grupo lo devuelve al rol en el que la organización inscribe a los miembros de inicio de sesión único, que es `user` a menos que un administrador lo haya cambiado en **Configuración > Autenticación**. Los usuarios que no están en ningún grupo vinculado también obtienen ese rol. Eliminar a un usuario de un grupo no lo elimina de la organización; para ello, desasígnalo o desactívalo en Okta.

## Microsoft Entra ID {#microsoft-entra-id}

Entra ID aprovisiona Tuist a través de una aplicación empresarial no de galería. Configura primero el <.localized_link href="/guides/integrations/authentication/sso#microsoft-entra-id">SSO de Microsoft Entra ID</.localized_link> si los usuarios también deben iniciar sesión con Entra ID.

La aplicación que registras para el inicio de sesión único y la aplicación empresarial que usas para el aprovisionamiento pueden ser la misma. El aprovisionamiento se configura en la entrada de la aplicación empresarial.

### Paso 1: Generar un token SCIM de Tuist {#entra-step-1}

1. En Tuist, navega a la **Autenticación** en la configuración de tu organización.
2. En la **sección de Aprovisionamiento SCIM** , copia la **URL del punto de conexión SCIM**. Debe terminar en `/scim/v2`.
3. Haz clic en **Generar token**.
4. Asigna un nombre al token (por ejemplo, `Entra ID`).
5. Copia el token generado. Tuist muestra el token solo una vez.

### Paso 2: Configurar el aprovisionamiento {#entra-step-2}

1. En el centro de administración de Microsoft Entra, ve a **Identidad > Aplicaciones > Aplicaciones empresariales** y abre la aplicación de Tuist.
2. Abre **Aprovisionamiento** y establece **el Modo de aprovisionamiento** a **Automático**.
3. Establece **la URL del inquilino** en la URL del punto de conexión SCIM de Tuist.
4. Establece **el Token secreto** en el token SCIM de Tuist. Introduce el token por sí solo, sin el prefijo `Bearer `; Entra ID añade el esquema automáticamente.
5. Haz clic en **Probar conexión**. Entra ID debería informar de que las credenciales proporcionadas están autorizadas.
6. Guarda la configuración.

### Paso 3: Establecer el atributo de coincidencia {#entra-step-3}

1. En **Asignaciones**, , abre **Aprovisionar usuarios de Microsoft Entra ID**.
2. Confirma que `userPrincipalName` o `mail` se asigna al atributo `userName` de SCIM, y que este atributo es el que se utiliza para **Prioridad de coincidencia 1**.
3. Elimina `externalId` de los atributos de coincidencia si está presente.

Tuist hace coincidir a los usuarios aprovisionados por `userName`. No almacena el identificador de objeto del directorio que Entra ID envía como `externalId`, por lo que un filtro sobre ese atributo no encuentra a un miembro existente y los ciclos de aprovisionamiento pueden comportarse de forma impredecible.

### Paso 4: Desactivar el aprovisionamiento de grupos {#entra-step-4}

En **Asignaciones**, configura **Aprovisionar grupos de Microsoft Entra ID** como deshabilitado.

Los grupos SCIM de Tuist son un grupo fijo por rol de organización en lugar de grupos de directorio que puedas crear, por lo que un intento de aprovisionar un grupo de directorio falla. En su lugar, asigna los roles como se describe a continuación.

### Paso 5: Asignar usuarios e iniciar el aprovisionamiento {#entra-step-5}

1. Abre la pestaña **aplicación empresarial** de la aplicación y asigna los usuarios o grupos que deben aprovisionarse en Tuist.
2. Vuelve a **Aprovisionamiento** e inícialo.
3. Revisa la pestaña **Miembros** de Tuist para verificar que los usuarios asignados aparecen en la organización.

Entra ID realiza el aprovisionamiento según su propia programación, que suele ser cada 40 minutos, por lo que los miembros no aparecen al instante. Utiliza **Aprovisionar bajo demanda** para probar un único usuario de inmediato.

Para probar el desaprovisionamiento, desasigna o deshabilita un usuario en Entra ID y verifica que desaparece de la pestaña **Miembros** de la organización de Tuist.

Si más adelante cambias el ámbito de aprovisionamiento, por ejemplo de **Sincronizar todos los usuarios y grupos** a **Sincronizar solo usuarios y grupos asignados**, haz clic en **Reiniciar aprovisionamiento** después. Entra ID aplica el nuevo ámbito, incluido el desaprovisionamiento de los usuarios que ya no están en él, solo después de un reinicio.

### Asignación de roles {#entra-assigning-administrators}

Tuist tiene tres <.localized_link href="/guides/server/accounts-and-projects#roles">roles</.localized_link>: `admin`, `user` y `viewer`. Para configurarlos desde Entra ID:

1. En **Registros de aplicaciones**, abre la aplicación Tuist y añade un rol de aplicación para cada rol de Tuist que quieras asignar. Configura **Tipos de miembro permitidos** a **Usuarios/Grupos** y **Valor** a `admin`, `user` o `viewer`.
2. En la **aplicación empresarial** pestaña, asigna a cada usuario o grupo uno de esos roles de aplicación. Un usuario puede tener varios roles de aplicación. Tuist aplica el más privilegiado, donde `admin` tiene prioridad sobre `user` y `user` sobre `viewer`, por lo que un usuario que pertenezca a grupos asignados a diferentes roles obtendrá el más alto de ellos.
3. En **Aprovisionamiento > Asignaciones**, abre el **Opciones avanzadas** desplegable y selecciona **Editar atributos de usuario de destino**. Añade un atributo llamado `roles` con **Tipo** establecido a `String` y **Multivalor** marcado.
4. En **Aprovisionamiento > Asignaciones > Aprovisionar usuarios de Microsoft Entra ID**, haz clic en **Añadir nueva asignación**. Establece **Tipo de asignación** a **Expresión**, **Expresión** a `AssertiveAppRoleAssignmentsComplex([appRoleAssignments])` y **Atributo de destino** al atributo `roles` que añadiste.
5. Mantén el ámbito de aprovisionamiento configurado en **Sincronizar solo usuarios y grupos asignados**. `AssertiveAppRoleAssignmentsComplex` no es compatible con **Sincronizar todos los usuarios y grupos**.

`AssertiveAppRoleAssignmentsComplex` envía todos los roles de aplicación que tiene un usuario y también envía las eliminaciones, por lo que quitar un rol en Entra ID degrada al usuario al rol más privilegiado que aún conserve. `SingleAppRoleAssignment([appRoleAssignments])` asignado a `roles[primary eq "True"].value` también funciona, pero solo envía un rol y Entra ID no garantiza cuál elige cuando un usuario tiene varios.

Cambiar los roles de aplicación de un usuario en Entra ID actualiza su rol en Tuist en el siguiente ciclo de aprovisionamiento. Un usuario aprovisionado sin un rol de aplicación, o con valores distintos a `admin`, `user` o `viewer`, obtiene el rol en el que la organización inscribe a los miembros de inicio de sesión único, que es `user` a menos que un administrador lo haya cambiado en **Configuración > Autenticación**.

## Comportamiento del ciclo de vida {#lifecycle-behavior}

Cuando tu proveedor de identidad asigna un usuario a la aplicación de aprovisionamiento, Tuist crea el usuario si el correo electrónico aún no es conocido por Tuist y luego lo añade a la organización. Si el correo electrónico ya pertenece a un usuario existente de Tuist fuera de la organización, Tuist añade a ese usuario y le envía un correo al respecto solo cuando la organización puede demostrar que el usuario le pertenece: el correo está en el <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">dominio de correo electrónico de inicio de sesión verificado</.localized_link> de la organización (en instancias autoalojadas, el dominio de correo electrónico de inicio de sesión guardado de un proveedor Okta o personalizado), o el usuario ha iniciado sesión a través del inicio de sesión único de la organización. También se vuelve a añadir un usuario que tu integración SCIM creó y que tu organización sigue gestionando por su cuenta, como se describe a continuación. De lo contrario, Tuist rechaza la solicitud con `409`, para que un proveedor de identidad no pueda incorporar a alguien a una organización, y bajo su requisito de inicio de sesión único, solo por conocer su correo electrónico. En su lugar, invita a esos usuarios desde la página de miembros de la organización; una vez que acepten, tu proveedor de identidad los gestionará como a cualquier otro miembro, y necesitará una nueva invitación para volver a añadirlos después de eliminarlos. Para implementar el aprovisionamiento a personas que ya tienen cuentas de Tuist, verifica el dominio de correo electrónico de inicio de sesión antes de asignarlas, para que el primer ciclo de aprovisionamiento no falle para cada una de ellas. Tuist también rechaza con `409` una cuenta creada por la integración SCIM de otra organización, para que un proveedor de identidad no pueda reclamar una cuenta que gestiona otra organización.

Tu proveedor de identidad puede cambiar el correo electrónico de un usuario (`userName`) solo cuando tanto el correo actual como el nuevo pertenecen a tu <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">dominio de correo de inicio de sesión verificado</.localized_link>, independientemente del proveedor de inicio de sesión único que uses, por lo que debes verificarlo antes de que tu proveedor de identidad realice cambios de correo. En las instancias autoalojadas, el dominio de correo de inicio de sesión guardado de un proveedor Okta o personalizado se considera verificado. Verificar un dominio requiere tener configurado el inicio de sesión único, por lo que una organización que solo usa SCIM no puede cambiar correos. Una organización solo puede verificar un dominio, así que tu proveedor de identidad no puede mover usuarios a otro dominio ni cambiar correos en los demás dominios de un Workspace.

Tu organización también debe seguir gestionando la cuenta de forma independiente. Esto significa que Tuist creó la cuenta a través de tu integración de SCIM y, desde entonces, el usuario no ha establecido una contraseña, no ha iniciado sesión con un proveedor distinto al inicio de sesión único de tu organización, no ha reclamado el registro de un agente ni se ha unido a otra organización. Un usuario que inició sesión y cuyo enlace de inicio de sesión único fue eliminado posteriormente, por ejemplo al eliminarlo de la página de miembros, vuelve a considerarse gestionado solo cuando su correo está en tu dominio de correo de inicio de sesión verificado y, en el caso de Google, una vez que vuelva a iniciar sesión. Una vez que un usuario reclama la cuenta al iniciar sesión de otra forma, la cuenta sigue siendo suya incluso si ese método de inicio de sesión se desvincula más tarde. Tuist rechaza cualquier cambio que no cumpla estas condiciones devolviendo un `400` y el tipo de error SCIM `mutability`. Lo rechaza de la misma manera mientras el usuario tenga una aplicación de autenticación configurada, para evitar que se pueda usar un correo nuevo para eludir la aplicación: el usuario desactiva la aplicación, tu proveedor de identidad envía el cambio y el usuario vuelve a configurar la aplicación. Tuist sigue aplicando una desactivación si se envía en la misma solicitud, pero no aplica cambios de rol. Tuist también rechaza crear usuarios en un dominio de inicio de sesión verificado por otra organización, o cambiarles el nombre a un dominio de ese tipo, así como en tuist.dev, el propio dominio de Tuist. Un cambio de nombre elimina el registro que demuestra que el usuario tenía control sobre la dirección anterior.

Cuando el propietario de una dirección fuera de tu dominio de correo electrónico de inicio de sesión verificado reclama una cuenta creada por tu integración SCIM, ya sea restableciendo su contraseña, iniciando sesión con un proveedor distinto al inicio de sesión único de tu organización o demostrando la dirección para conectar un agente, su membresía en tu organización termina, porque nunca aceptaron formar parte de ella. La membresía se mantiene si es el único miembro de la organización. Tu proveedor de identidad recibirá entonces un `404` para ese usuario y un `409` si intenta crearlo de nuevo. Invítalo desde la página de miembros para volver a añadirlo, o verifica el dominio de correo electrónico de inicio de sesión antes de aprovisionar para que reclamar una cuenta no afecte a la membresía. En las instancias autoalojadas, el dominio de correo electrónico de inicio de sesión guardado de un proveedor Okta o personalizado se considera verificado.

Cuando tu proveedor de identidad desasigna o desactiva al usuario, Tuist elimina su rol en la organización, pero conserva el registro del usuario y cualquier trabajo que le pertenezca. La inscripción automática no vuelve a añadir a un usuario desaprovisionado, incluso si tu organización la activa más tarde; solo lo hace tu proveedor de identidad al aprovisionarlo de nuevo, una invitación o un administrador al añadirlo. Cuando tu organización inscribe automáticamente a los usuarios de inicio de sesión único, Tuist también desvincula tu inicio de sesión único de su cuenta, tal como lo hace al eliminar un miembro de la página de miembros, para evitar que la inscripción automática lo mantenga en la organización. Hasta que vuelva a iniciar sesión a través de tu inicio de sesión único, tu proveedor de identidad solo puede volver a añadirlo si su correo electrónico está en tu dominio de correo de inicio de sesión verificado, tu organización aún gestiona la cuenta de forma independiente, como se describe anteriormente, o, para un usuario creado por tu integración SCIM, su correo electrónico está en tu dominio de Google Workspace y no ha reclamado la cuenta de otra manera. El desaprovisionamiento no deshabilita al usuario a nivel global, porque el mismo usuario de Tuist puede pertenecer a otras organizaciones.

Tuist expone tres grupos SCIM sintéticos: `Tuist Admins`, `Tuist Users` y `Tuist Viewers`. Añadir un miembro a un grupo establece su rol en la organización. Eliminar a un miembro del grupo que coincide con su rol actual lo devuelve al rol de inscripción, y la membresía en sí solo termina cuando el usuario es desasignado o desactivado. Los proveedores de identidad también pueden establecer el rol a través del atributo SCIM `roles` en un usuario, con un valor de `admin`, `user` o `viewer`. Un proveedor de identidad que envía varios valores obtiene el más privilegiado de ellos, donde `admin` tiene prioridad sobre `user` y `user` tiene prioridad sobre `viewer`.

## Funcionalidades SCIM compatibles {#supported-scim-features}

Tuist admite los endpoints SCIM 2.0 que los proveedores de identidad necesitan para la gestión del ciclo de vida:

- `POST`, `GET`, `PUT`, `PATCH` y `DELETE` para `/Users`.
- `GET` y `PATCH` para `/Groups`.
- Endpoints de descubrimiento SCIM para `/ServiceProviderConfig`, `/ResourceTypes` y `/Schemas`.
