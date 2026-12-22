# BetterAura v1.0.0

Port personal (**no oficial**) basado en **AURA v1.1.5** (rama fuente `aura-1.1.5`, commit `b6a6f64`, motor **VODKA 0.8.0**), con el motor compilado desde el código fuente y ajustes propios para **NVIDIA GTX 1660 6 GB + AMD Ryzen 3 4100 (4C/8T) + 16 GB de RAM** en Windows 10/11 x64.

> No es la versión oficial de AURA ni de VODKA. Todo el crédito del motor base es de sus autores (ver **Créditos y licencia** al final). BetterAura no incluye archivos, código ni recursos del juego.

## Qué trae diferente respecto de AURA v1.1.5

### Motor (`betteraura.exe`, compilado desde fuente)
- Compilado con Rust 1.98.1, MSVC y `-C target-cpu=x86-64-v3` (AVX2/FMA/BMI, soportado por Ryzen 3 4100), con LTO y `codegen-units=1`.
- **Parche para CPUs de 4 núcleos / 8 hilos** en `crates/larp-gpu/src/list/thin.rs`: las listas diferidas (`LARP_DEFER_LISTS`) quedan **desactivadas por defecto cuando el proceso tiene 8 procesadores lógicos o menos**. En esa configuración los hilos traductores seguían produciendo esperas `thin_wait_ms` de segundos al traducir listas mientras el juego hace streaming; ahora se traduce en los hilos del juego, como en la 1.0.x. Se puede forzar con `defer_lists = on` o `auto` en `options.ini` (útil si tenés 6C/12T o más), o apagar a mano con `off`.
- El resto del motor es el de AURA v1.1.5 (correcciones de texturas/crash de la 1.1.3–1.1.5, VODKA 0.8.0).

### Perfil de rendimiento por defecto (`options.ini` + `data/7952987A/settings.ini`)
- **Video:** 1920×1080, FSR modo **Performance**, sharpening 0.4, **generación de cuadros 2x con FSR**, **motion blur apagado**, depth of field apagado.
- **CPU (lo que más pesa en el Ryzen 3 4100):** `draw_scale = 50%`, `crowd_density = 50%`, `traffic_density = 50%`, `bvh_quality = low`, sombras direccionales `low`, GI `low`, sombra en pantalla direccional `0`.
- **Texturas/memoria:** `texture_detail = 2 levels down`, `stream_budget = 1700` (valor de 6 GB de AURA 1.1.5), `dyn_lod = 15,19,0.5,0.5`.
- **Tope:** 30 fps reales (`frame_rate = 30`, `desired_fps = 30`); con la generación 2x se muestran hasta 60.
- **Luz en sombra/interiores:** `room_floor = v12` (0,03 en vez de 0,008), `LARP_AMBIENT = 1.0` (parte completa de la estimación) y `LARP_AMBIENT_SKY = 1.4` (más luz de cielo en la sombra de la calle); `ambient_estimator = stabilized`, `room_light_units = new`, `local_exposure = on`.

### Lanzador propio
- `BetterAura.cmd` + `bin\launch-betteraura.ps1` + `bin\configure.ps1`. La primera vez que lo abrís te pide la carpeta del juego (la que contiene `game_scarlett_master.exe`).
- No se redistribuye el `Aura Launcher.exe` cerrado de AURA (no es GPL): BetterAura se inicia con `BetterAura.cmd`. El menú **F10** dentro del juego sigue disponible para cambiar calidad, luz, generación de cuadros, etc.
- Caché propia en `cache-betteraura\`, saves y `settings.ini` en `data\7952987A\`, logs en `logs\`.

## Requisitos
- Copia propia del juego **build `b99f876b`** (`game_scarlett_master.exe`). No se incluye ningún archivo del juego.
- Windows 10/11 x64, CPU con AVX2 (Ryzen 3 4100 o superior), 16 GB de RAM (recomendado commit de 32 GB+ con pagefile), GPU NVIDIA GTX 16 / RTX con DXR 1.0+ (el motor usa el camino de ray tracing en software de AURA para GTX 16).
- Visual C++ 2015–2022 x64 (`vcruntime140_1.dll`, `msvcp140.dll`), driver NVIDIA actualizado.
- `engine\` ya incluye los runtimes que usa el motor (D3D12 Agility SDK, FSR, XeSS, DLSS/Streamline/MFG/OptiScaler para quien tenga RTX, SDL3), con sus licencias en `engine\licenses\`.

## Instalación y uso
1. Extraé el ZIP completo (`BetterAura-v1.0.0-windows.zip`) en una carpeta tuya, fuera de la carpeta del juego. No lo ejecutes desde dentro del ZIP.
2. Si venís de AURA (1.1.2 o 1.1.5): copiá tu carpeta `saves` de `data\7952987A\saves` a `BetterAura\data\7952987A\saves` **antes** de empezar. No copies el `settings.ini` viejo: BetterAura ya trae su perfil; si querés, ajustá en F10.
3. Doble clic en **`BetterAura.cmd`**. La primera vez pedirá la carpeta del juego; después arranca.
4. La primera apertura compila shaders/pipelines para tu placa y tarda bastante: no cierres el juego hasta que termine.
5. Para cerrar, guardá en el juego y cerrá normalmente (o cerrá la ventana del juego).

### Ajustes rápidos en F10 (sin salir del juego)
- **Más FPS:** subí `Draw distance scale` a 30–40%, `Crowd/Traffic density` a 25–40%, o probá FSR **Ultra Performance** (se ve más blando).
- **Más calidad:** `FSR Balanced/Quality`, `texture_detail` a 1 nivel abajo, `Draw distance scale` 65–80%, `Crowd/Traffic density` 65–75%.
- **Luz en sombra:** `Shade` (`v11` aclara techados, `middle`/`contrast` más oscuro), `Indirect light` (`stabilized` por defecto; `darner`/`legacy` para comparar), `Indoor ambient floor` (`v12` ya aplicado).
- **Motion blur:** ya queda apagado por defecto; se puede prender en F10.
- **Listas diferidas:** en `options.ini`, `defer_lists = on` o `auto` las vuelve a activar (para CPUs de 6C/12T o más); en 4C/8T `off` evita las esperas `thin_wait_ms` de segundos.

## Limitaciones conocidas (heredadas de AURA en GTX 16)
- La GTX 1660 es DXR 1.0: AURA usa ray tracing en software con rayos que “siempre erran” (`LARP_SOFT_RT_MISS=1`). No hay GI real por rayos trazados ni sombras RT reales; la luz en sombra/interiores sale del estimador de ambiente (Darner) más la grilla de vóxeles. BetterAura sube ese piso de luz, pero no crea iluminación global real.
- El FPS en zonas con mucha geometría/tráfico depende del CPU (Ryzen 3 4100). Bajar calidad gráfica que solo carga la GPU (FSR, sombras) casi no mueve el FPS real; por eso el perfil ataca densidad de tráfico/peatones, distancia de dibujado, listas diferidas y workers.
- `frame_generation = 2x` requiere FSR/XeSS como upscaler. Si aparece algún artefacto de frame gen, probá apagarla en F10 y comparar.

## Créditos y licencia
- **GPL-3.0-or-later**: este proyecto y el motor derivan de software GPL. El texto de la licencia está en `LICENSE` / `engine\LICENSE`. El código fuente correspondiente de BetterAura (motor + scripts + este perfil) está en **https://github.com/GaelSchenone/BetterAura** (tag `v1.0.0`).
- **AURA** — nogueiraaaabb, https://github.com/nogueiraaaabb/aura — versión base v1.1.5 (rama `aura-1.1.5`, commit `b6a6f64`). Todos los créditos del proyecto original y de su launcher (iBraga29, no incluido en BetterAura) son de sus autores.
- **VODKA** — skuza-oss y contribuidores, https://github.com/skuza-oss/vodka — motor base v0.8.0 (dentro de la rama de AURA).
- **larp / LarpCity** — https://github.com/larpcity/larp y contribuidores (capa de compatibilidad Xbox Series → D3D12).
- **Darner** — TrustNo1 y contribuidores (luz ambiente estimada, binds de mouse/teclado, hooks).
- **Runtimes de terceros** incluidos en `engine\` (D3D12 Agility SDK, FidelityFX FSR, Intel XeSS, NVIDIA DLSS/Streamline, MFG, OptiScaler, SDL3, D3D12MA, etc.) tienen sus propias licencias en `engine\licenses\` y junto a cada archivo; no son parte del código GPL de BetterAura.
- BetterAura no está afiliado a Rockstar Games, Take-Two Interactive, nogueiraaaabb (AURA) ni skuza-oss (VODKA), y no incluye archivos del juego.
