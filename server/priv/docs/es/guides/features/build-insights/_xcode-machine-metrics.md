## Métricas de la máquina {#machine-metrics}

El análisis de compilaciones puede incluir métricas de rendimiento a nivel de máquina (uso de CPU, memoria, red y disco) capturadas durante la compilación. Para habilitar esta función, configura un demonio en segundo plano ligero que muestree continuamente las métricas del sistema:

```bash
tuist setup insights
```

Esto ejecuta un demonio local que muestrea métricas en segundo plano. Los datos son recogidos automáticamente por `tuist inspect build` y se suben junto con el informe de compilación.

Las métricas de disco incluyen la actividad de lectura y escritura y, con una CLI y un servidor compatibles, el espacio total y disponible en el volumen de datos del sistema de macOS (","). El espacio disponible excluye el espacio purgable. El gráfico de espacio en disco muestra el espacio utilizado (total menos disponible) junto con la capacidad total durante la compilación, no solo en el momento de la subida. No mide volúmenes externos separados utilizados para un checkout o DerivedData.`/System/Volumes/Data`Después de actualizar la CLI, reinicia un muestreador existente con

seguido de `tuist teardown insights` . El muestreo debe estar ejecutándose durante la compilación; los informes antiguos y las mediciones fallidas no tienen valores de espacio en disco y no se muestran como cero. Las muestras de espacio en disco siguen la retención existente de métricas de la máquina de 90 días. `tuist setup insights`!TIP

> [CI]
> **Ejecuta**
>
> en tus máquinas de CI antes de compilar para capturar también las métricas de la máquina. `tuist setup insights` Para dejar de recopilar métricas de la máquina, ejecuta:

Esto descarga el LaunchAgent del demonio, elimina su plist y borra las métricas muestreadas y los registros del demonio de

```bash
tuist teardown insights
```

, por lo que no queda nada ejecutándose en segundo plano. `~/.local/state`%20
