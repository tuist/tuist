---
{
  "title": "smolagents",
  "titleTemplate": ":title · Sandboxes · Funcionalidades · Guías · Tuist",
  "description": "Ejecuta el código que escribe un CodeAgent de smolagents en Tuist Sandboxes, en Linux o en macOS con Xcode, con el paquete tuist-smolagents."
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) es la biblioteca de agentes de Hugging Face. Su `CodeAgent` escribe cada acción como código Python, y un [ejecutor de código](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) decide dónde se ejecuta ese código. El paquete `tuist-smolagents` lo ejecuta en un <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> de Tuist, en Linux o en un Mac con Xcode, para que un `CodeAgent` pueda compilar y probar código para plataformas de Apple. El modelo sigue ejecutándose en tu máquina; solo el código del agente y su salida viajan hacia y desde el sandbox.

## Instalación {#install}

```bash
pip install tuist-smolagents
```

El paquete necesita Python 3.10 o posterior y `smolagents` 1.25.0 o posterior.

## Autenticación {#authenticate}

Crea un <.localized_link href="/guides/server/authentication#account-tokens">token de cuenta</.localized_link> con el scope `account:sandboxes:write` y configúralo con el handle de tu cuenta:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

También puedes pasarlos en el código, como `token` y `account_handle`.

## Ejecutar un CodeAgent en un sandbox {#agent}

Pasa un `TuistExecutor` al agente como su `executor`. Usar el agente como un gestor de contexto elimina el sandbox cuando el agente termina. Este agente comprueba el toolchain de Swift en un Mac:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

El sandbox mantiene un proceso de Python para el agente, por lo que las variables y las importaciones se conservan de un paso a otro, al igual que con los otros ejecutores de smolagents. Los logs de cada paso incluyen la salida de los procesos que inicia, como `xcodebuild` o `swift test`, para que el agente pueda ver los errores del compilador. Sin el gestor de contexto, llama a `agent.cleanup()` o `executor.cleanup()` para eliminar el sandbox.

`additional_imports` lista los paquetes a `pip install` en el sandbox. smolagents no pasa los `additional_authorized_imports` del agente a un ejecutor que crees tú mismo, así que inclúyelos en ambos lugares. Los módulos de la biblioteca estándar como `subprocess` se omiten.

## Elegir Linux o macOS {#platforms}

Los sandboxes se ejecutan en Linux a menos que establezcas `platform` en `darwin`. `create_kwargs` acepta cualquier otro campo de un sandbox, como su duración, tamaño o Xcode:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

Consulta <.localized_link href="/guides/features/sandboxes#xcode">Elegir un Xcode</.localized_link> y <.localized_link href="/guides/features/sandboxes#platforms">Linux y macOS</.localized_link> para ver las versiones y tamaños disponibles. Un sandbox tiene una duración predeterminada de dos horas; `lifetime_seconds` permite configurar hasta un día.

Cuando todos los hosts están ocupados, el ejecutor sigue solicitando un sandbox durante hasta cinco minutos; `capacity_wait_seconds` cambia este tiempo.

## Límites {#limits}

Al igual que los otros ejecutores remotos de smolagents, `TuistExecutor` no es compatible con agentes gestionados. Los valores que devuelve el agente se transmiten como JSON; establece `allow_pickle=True` para aceptar también valores que solo pickle puede transportar, y hazlo solo si confías en el código del sandbox, ya que la deserialización puede ejecutar código arbitrario.
