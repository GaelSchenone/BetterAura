# BetterAura — Plan por fases: 30 fps estables con alta fidelidad

**Objetivo:** 30 fps reales estables (33,3 ms/frame) en el Ryzen 3 4100 (4C/8T, Zen 2) con una GTX 1660 6 GB, 16 GB de RAM y Windows 11, manteniendo la mayor fidelidad posible respecto del juego original (texturas nativas, densidad/distancia al 100 %, luz/sombras de consola). Sin recortes baratos de calidad: las ganancias salen de hacer el motor más eficiente en CPU, memoria y Soft RT.

## 1. Punto de partida (lo que ya tenemos)

| Qué | Dónde / valor |
|---|---|
| Repo público | https://github.com/GaelSchenone/BetterAura (GPL-3.0-or-later) |
| Release base | `v1.0.0` (tag/commit `bc0800a`, base AURA v1.1.5 `b6a6f64` / VODKA 0.8.0) |
| Motor | `engine\betteraura.exe`, Rust 1.98.1 + MSVC + DXC, `-C target-cpu=x86-64-v3`, fat LTO |
| Parche ya incluido | `crates/larp-gpu/src/list/thin.rs`: listas diferidas off por defecto con ≤8 hilos lógicos (`LARP_DEFER_LISTS=1/auto` las fuerza); test OK |
| Perfil de lanzamiento | FSR Performance + FG 2x FSR, motion blur/DoF off, draw/crowd/traffic 50 %, textura 2 niveles abajo, tope 30, `stream_budget 1700`, luz `room_floor=v12`, `LARP_AMBIENT=1.0`, `LARP_AMBIENT_SKY=1.4` |
| Rama de trabajo | `perf/cpu-memory`: instrumentación de hooks por tipo/fase y `rtproxy` (`still_ms`, `moving_ms`, `moved_ms`) |
| Herramientas en la PC | Rust 1.98.1, VS Build Tools 2022, Windows SDK/DXC 10.0.26100, Git, gh, Node |
| Analizador | `tools/betteraura/analyze-log.mjs` (fps, hitches, hooks por tipo y fase, `rtproxy`, streaming) |
| Copia estable | `C:\Users\Samanta\Documents\BetterAura-windows\BetterAura` (v1.0.0; no se sobrescribe) |
| Laboratorios | `BetterAura-lab2` (medición base), `BetterAura-lab3` (hooks + fast path); builds aparte, nunca sobre la copia estable |

### Hardware y límites medidos
- **CPU:** Ryzen 3 4100 (4 núcleos / 8 hilos, Zen 2, AVX2). Es el cuello principal.
- **GPU:** GTX 1660 6 GB (DXR 1.0). En juego real: **~0,03 ms de GPU por frame** (el juego va limitado por CPU) → hay margen GPU de sobra para fidelidad y para sacar trabajo de CPU.
- **RAM:** 16 GB dual channel + pagefile; el commit/uso de RAM aprieta en arranque y streaming.

### Medición base: lab2 (83,7 min, 418 muestras de juego con draws ≥ 1500)

| Métrica | lab2 (juego) |
|---|---|
| FPS host | **p50 16,0** · p95 22,5 · p99 23,8 · media 16,6 |
| `prep` (submission host) | 8,0 ms/frame |
| GPU | 0,03 ms/frame |
| `draws` | 4372 /frame |
| `hooks` (`with_state`) | **319,1 ms/frame sumados entre hilos** · **141.916 llamadas/frame** · **2,25 µs/llamada** |
| `thin_wait` | 0 (listas diferidas off) |
| Streaming | 0 eventos de presión · `card_mb` máx. 4843 / 5035 |
| Hitches | 236 (2,8/min) · ≥500 ms: 6 (9,4 s) · `pso` suma 10,3 s, máx. 3,0 s |
| `rtproxy` | 547 s de CPU en 2454 s = **22,3 % de un núcleo** · `still_ms` 454,5 s (18,5 %) · `moving_ms` 75,5 s (3,1 %) · `moved_ms` 1,0 s |

**Lectura:** el FPS no se va en `prep` (8 ms) sino en los **hooks de traducción de listas** (319 ms/frame repartidos entre los hilos de grabación) y, en segundo lugar, en `rtproxy` (0,22 núcleo, 83 % relleno estático `still_ms`). Aun con overhead cero de AURA, el título solo deja ~18–20 fps: el objetivo es acercarnos al techo real, no prometer 30 mágicos. Sin embargo, recortar el costo por llamada es la palanca principal que queda.

### Protocolo de prueba (laboratorios)
1. Cada build nuevo va a su propia carpeta `BetterAura-labN\BetterAura`, copiando saves y `game-dir.txt` del laboratorio anterior, sin `cache-betteraura\pipelines` (el manifiesto liga el hash del exe; copiarlo dispara ~83k pipelines a compilar) y conservando `dstorage`/`shaders`.
2. Primera entrada en frío: dejar que compile los pipelines que el mundo pide; después jugar normal 10–15 min por la misma zona/ruta.
3. Analizar `logs\play.log` (o `logs\old\play-completo-*.log`) con `node tools\betteraura\analyze-log.mjs`.
4. Un cambio por build, con mediana A/B contra la build anterior; las métricas de `hooks` incluyen el costo del cronómetro cuando `profile_hooks=on`, así que el A/B final de FPS se hace con `profile_hooks=off`.
5. No tocar `BetterAura-windows` ni los saves del usuario durante el test; nunca correr el juego mientras se compila o analiza.

## 2. Fases

### Fase 1A — Hot path de traducción/submission (en curso: lab3)
**Datos:** 141.916 llamadas/frame a `with_state` cuestan 319 ms/frame (2,25 µs/llamada). Todavía no se sabe qué tipos de llamada se llevan esos ms.
- **lab3 (construida):**
  - `hookprof.rs` + `list.rs`: tiempo y llamadas por tipo de hook (`draw`, `draw_indexed`, `srv`, `uav`, `view`, `constants`, `table`, `targets`, `vertex`, `dispatch`, …).
  - `draw.rs`: fases dentro del draw/bind (`probe`, `prep`, `bind_head`, `bind_stages`, `bind_tail`, `input_buffers`, `targets_used`).
  - Fast path real: `State::set_targets` con los mismos handles y depth ya resueltos no vuelve a leer descriptores ni a copiar el estado (se cuenta como `targets_same`).
- **Siguiente (lab4):** atacar el tipo/fase que lidere el desglose de lab3 (p. ej. `bind_stages`, `srv`, `constants`, `table`): recortar trabajo por llamada, evitar locks/copias/búsquedas repetidas, fast paths para estado idéntico con contadores, y A/B.
- **Aceptación:** bajar de forma clara los ms/frame de hooks (costo por llamada) sin cambios visuales; hitches y p50 mejores. El A/B final se valida con `profile_hooks=off`.

### Fase 1B — Pipelines e hitches (`pso_wait`)
- Precalentar pipelines en menú/carga antes de entrar al mundo.
- Revisar el cap de compilación en mundo (`in_world_pipeline_workers`) y workers de arranque.
- Evitar que copiar caché entre builds dispare la cola de ~83k pipelines.
- **Aceptación:** `pso_wait` casi nulo en régimen; menos hitches ≥500 ms (hoy 6, hasta 3 s).

### Fase 1C — Scheduling 4C/8T
- A/B de `subrender_workers` (5 vs 6 vs auto) y `in_world_pipeline_workers`.
- Revisar prioridades/afinidad y oversubscripción (6 hilos de grabación + render + streaming + audio en 4 núcleos).
- **Aceptación:** menos contención y p95 de frame time menor con el mismo trabajo.

### Fase 1D — `rtproxy` fuera de la CPU (22,3 % de un núcleo)
- **Barato primero:** en ≥8 hilos `threads()` es 1, pero `fill_at` con >48 instancias igual crea un hilo extra y una rejilla propia de 256 KB que luego fusiona; llenar directo en la rejilla cuando hay un solo hilo. Reutilizar/rearmar solo regiones cambiadas en `still`.
- **Fuerte:** llevar el llenado a compute shader GPU (buffer de triángulos cuantizados, rasterizado de estáticos y móviles en la rejilla, `publish` de header) con fallback CPU (`LARP_RT_PROXY_GPU=0`) y tests de conteo. La GPU está ociosa (0,03 ms/frame).
- **Aceptación:** `rtproxy` < 5 % de un núcleo; `ms_a_grid` CPU ~0; sin regresiones visuales; base para sombras/AO de Fase 3.

### Fase 2 — Memoria, streaming y perfil de fidelidad
- Corregir el `settings.ini` de release (hoy 1664×936 / FSR Balanced) al perfil `P` previsto (1920×1080, FSR Performance).
- Crear perfiles `P` (rendimiento actual) y `F` (fidelidad: densidad/distancia 100 %, textura nativa, `stream_budget 3976`).
- Revisar `pager.rs`, `cardmem.rs`, `texevents.rs`, `mips.rs` (evicción, residencia, caché de disco, RAM 16 GB) y medir `F`.
- **Aceptación:** 0 eventos de presión de streaming en 10 min con `F`, VRAM ≤ 5035 MB, sin pop-in ni pérdida de FPS frente a `P`.

### Fase 3 — Soft RT: luz, GI, AO, sombras y reflejos con más fidelidad
Con la GPU ociosa (0,03 ms/frame actual), gastar hasta ~10–16 ms/frame en luz sin tocar el cuello CPU:
- **3A — Luz indirecta (`ambient.rs`):** GI aproximada por pantalla con profundidad/normales, rebote de lo iluminado por el sol, AO de contacto y estabilización temporal; conservar el estimador actual como fallback.
- **3B — Sombras/oclusión con la rejilla de Fase 1D:** AO y sombras suaves/penumbras, transición calle→interior; evitar el look "de juguete" con luces planas.
- **3C — Reflejos/especular:** mejorar `LARP_AMBIENT_SPECULAR`, espejos/reflejos sin cielo en interiores, transiciones día/noche; controlar ruido/parpadeo.
- **Aceptación:** capturas comparativas en los mismos encuadres (calle en sombra, interior, noche, reflejos) contra el original; sin flicker nuevo; perfil `F` sigue ≥ su FPS de partida con GPU < 33 ms/frame.

### Cierre y releases
- Cada fase aprobada se documenta en `docs/betteraura/`, se mergea a `main` y se publica como pre-release (`v1.1.0-alpha.N`) con ZIP y SHA-256.
- `v1.0.0` queda como fallback estable; todo cambio conserva GPL-3.0-or-later, créditos y fuente pública.
- **Diferido hasta OK explícito del usuario:** launcher propio, logo/icono, rebranding visible AURA→BetterAura y textos en español.

## 3. Reglas de trabajo
- Una variable por cambio; sin tuning a ciegas; flags de entorno y fallback para todo.
- No bajar calidad para "llegar" a las métricas: la meta es 30 fps **con** fidelidad.
- Cada build de prueba lleva al menos una optimización real; cada cambio: medición A/B, chequeo visual cuando toca luz/calidad, tests y commit chico.
- Si el techo real resulta ser el código del título aun minimizando el overhead, se documenta y cualquier palanca de calidad se decide explícitamente.

## 4. Riesgos
| Riesgo | Mitigación |
|---|---|
| Rejilla GPU: sincronización/layout distinto al que esperan los shaders | Mantener layout actual del bitset, tests de conteo, fallback CPU por env |
| Título cerrado y parcheado (subrender/hooks) | Cambios mínimos, flags, volver atrás con datos |
| RAM 16 GB / VRAM 6 GB con presupuestos nativos | Fase 2 antes de subir fidelidad visual; medir presión |
| Comparación visual subjetiva | Capturas fijas, mismo save/hora/clima, revisión lado a lado |
| Tiempos de build (LTO ~5–17 min) | Agrupar cambios por tanda, no recompilar por cada línea |
