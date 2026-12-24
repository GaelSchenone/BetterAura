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
| Copia de prueba | `C:\Users\Samanta\Documents\BetterAura-windows\BetterAura` (con saves actuales y `game-dir.txt`) |
| Rama de trabajo | `perf/cpu-memory`, commit `1f93ce6`: instrumentación por fases de la rejilla de vóxeles (`still_ms`, `moving_ms`, `moved_ms`) |
| Herramientas en la PC | Rust 1.98.1, VS Build Tools 2022, Windows SDK/DXC 10.0.26100, Git, gh |
| Tiempos de build | release completa ~18 min en frío; relink de `larp` ~5 min; test release de `larp-gpu` ~10 min |

### Hardware y límites medidos
- **CPU:** Ryzen 3 4100 (4 núcleos / 8 hilos, Zen 2, AVX2). Es el cuello principal.
- **GPU:** GTX 1660 6 GB (DXR 1.0, sin inline ray queries). En los logs de juego: **~1,9 ms de GPU por frame y 12–15 % de uso** → hay margen GPU de sobra para fidelidad.
- **RAM:** 16 GB dual channel 3200 + pagefile de ~24 GB (commit ~40 GB). El commit/uso de RAM aprieta en arranque y streaming.
- **Log 1.1.5 (7 min de juego, 14–17 fps):** frames de 60–97 ms; `prep_ms` ~8 ms de media; `thin_wait_ms` hasta 6,1 s (ya atacado); `pso_wait_ms` 5–9 s en los primeros minutos (compilación de pipelines); `rtproxy` (`ms_a_grid`) 45–574 ms por rejilla, 3–9 rejillas cada ~5 s (+ 46–247 bottoms a 1,2–1,5 ms) ≈ **25–40 % de un núcleo** en calles llenas; 4–7 k draws/frame.
- **Código clave:** `rtproxy.rs` (rejilla voxel 128×128×64 en CPU, 1 hilo en ≤12T), `ambient.rs` (estimador de luz 64×36 celdas / 160×90 puntos, sin oclusión salvo pliegues), `subrender.rs` (6 hilos de grabación vs 5 del título en ≤12T, LPT), `pipeline::make` (compilación en mundo, cap 1), `pager.rs`/`cardmem.rs`/`texevents.rs`/`mips.rs` (streaming y VRAM), `descriptor/*`, `barriers.rs`, `heapfeed.rs`.

### Medición de referencia
| Métrica | 1.1.2 (off thin) | 1.1.5 stock | Meta BetterAura (perfil Fidelidad) |
|---|---|---|---|
| fps host en juego (p50) | 14–17 | 14–17 | **≥ 30** |
| p95 frame time | ~60–90 ms | ~60–97 ms | **≤ 36 ms** |
| p99 frame time | — | — | **≤ 40 ms** |
| hitches > 100 ms | frecuentes | hasta 6–9 s (thin/pso) | **0 en régimen** |
| uso GPU | ~13 % | ~12–15 % | < 50 % (≤ 16 ms/frame) |
| fidelidad | FSR Perf, densidad 50 % | setting stock | **texturas nativas/1 nivel, densidad y distancia 100 %, luz mejorada** |

## 2. Cómo medimos (protocolo fijo)

1. **Carpeta de laboratorio** `BetterAura-lab` (separada de la copia estable), save fijo copiado y `game-dir.txt`; caché caliente tras una primera partida de calentamiento.
2. **Rutas de prueba (8–10 min cada una, mismo save/hora):**
   - A: conducción rápida por centro urbano (streaming + densidad).
   - B: calle en sombra + interior/tienda (luz indirecta, sombras).
   - C: tráfico/peatones densos (CPU de simulación y draws).
3. **Cada corrida** guarda `logs/play.log` y, si hay cambios de luz, capturas en los mismos encuadres.
4. **Analizador** (`tools/betteraura/analyze-log.mjs`, se crea en Fase 0) sobre `play.log`: fps p50/p95/p99, frame time, `prep_ms`, `thin_wait`, `pso_wait`, hitches ≥50/100/250/500 ms por minuto, fases de `rtproxy` (`still_ms`, `moving_ms`, `moved_ms`, `ms_a_grid`), presión de streaming y memoria de placa, tiempos GPU.
5. **A/B:** un solo cambio por commit, con flag de entorno para volver atrás; alternar builds en la misma sesión; mínimo 2–3 corridas por variante para cambios de scheduling/memoria.
6. **Perfiles de configuración:** `P` (rendimiento, el perfil actual de v1.0.0) y `F` (fidelidad objetivo: `stream_budget = 3976`, `texture_detail = full`, `draw_scale / crowd_density / traffic_density = 100 %`, FSR Balanced/Quality + FG 2x, motion blur off). El objetivo se mide en `F`; `P` queda como fallback.

## 3. Fases

### Fase 0 — Laboratorio de medición y línea base (1–2 días)
- Compilar `BetterAura-lab` desde `perf/cpu-memory` con los contadores nuevos de `rtproxy` (`still_ms`, `moving_ms`, `moved_ms`).
- Escribir `tools/betteraura/analyze-log.mjs` y documentar el protocolo de rutas.
- Crear los perfiles `F` y `P` como archivos de configuración separados (sin tocar la copia estable).
- Correr línea base: AURA 1.1.5 stock (ya hay logs), BetterAura v1.0.0 perfil `P` y perfil `F`.
- Informe `docs/betteraura/baseline.md` con tabla comparativa y ranking de los 3 mayores consumidores de CPU.

**Salida:** línea base reproducible en `F` y `P`, cuantificación de `rtproxy` por fase, y decisión de por dónde empezar Fase 1 con números, no intuición.

### Fase 1 — Proxy RT / rejilla de vóxeles fuera de la CPU (3–5 días)
**Problema:** `rtproxy.rs` llena en CPU una rejilla de 128×128×64 (celdas de 0,5 m) con 1 hilo en CPUs ≤12T; los logs muestran 45–574 ms por rejilla y hasta ~40 % de un núcleo en calles llenas, justo cuando el juego necesita CPU. Además la rejilla es gruesa y se refresca cada 0,5–1,5 s.
- **1A (rápido, según medición):** si dominan `still_ms` (rearme de la grilla estática) o `moving_ms`: refresco incremental por regiones, runs más finos, paralelizar el rearme estático con hilos de prioridad baja, y evitar copias/limpiezas completas.
- **1B (fuerte):** llevar el llenado a **compute shader en GPU**:
  - subir una vez los triángulos cuantizados de cada bottom level a un buffer de storage (decodificación sigue en el hilo worker);
  - compute shader rasteriza instancias estáticas y móviles en la rejilla (capas still/moving) usando el ring de buffers que ya existe en `rtproxy.rs` (`RING_BUFS`, `publish`, `voxels_address`);
  - `publish` pasa a publicar índice/header y el grid queda en memoria GPU; el camino CPU se conserva como fallback (`LARP_RT_PROXY_GPU=0`) y para tests.
- **Aprovechar el margen GPU:** rejilla más fina (p. ej. 0,25 m) y refresco más frecuente son gratis en CPU y mejoran sombras/oclusión de los walks (base para Fase 4).
- **Aceptación:** tiempo CPU de `rtproxy` < 5 % de un núcleo; `ms_a_grid` CPU ~0; sin regresiones visuales ni de tests; FPS p50 y hitches mejoran en calles llenas. Riesgo: sincronización CPU/GPU y layout de bits; mitigado con tests y fallback.

### Fase 2 — Scheduling CPU 4C/8T, subrender y pipelines (2–4 días)
- **Subrender (`apps/larp/src/subrender.rs`):** medir `LARP_SUBRENDER_WORKERS=5` (título solo) vs 6 (default actual) vs 7, y el costo del scheduler LPT/hoisting; ajustar el default de `default_workers` para ≤8 hilos si conviene. Revisar prioridades/afinidad y oversubscripción (6 hilos de grabación + render + streaming + audio en 4 núcleos).
- **Pipelines (`crates/larp-gpu/src/pipeline/make.rs`):** eliminar los `pso_wait` de 5–9 s en juego: precalentar pipelines antes de entrar al mundo (aprovechando `prepare-shaders`/espera en menú), mantener la compilación fuera del camino crítico y ajustar el cap en mundo; `LARP_PIPELINE_WORKERS`/`COMPILE_RAM_LOW_MB` según RAM real (16 GB).
- **Listas (`thin.rs`):** verificar `thin_wait_ms = 0` en régimen con nuestro default; si el costo inline de traducción aparece en `prep_ms`, optimizar los caminos calientes medidos.
- **Hot paths medidos** en Fase 0 (`descriptor/stage.rs`, `barriers.rs`, `heapfeed.rs`, `draw.rs`): solo cambios guiados por perfil.
- **Aceptación:** `pso_wait` ~0 en régimen; menos hitches ≥50 ms; p95 de frame time menor en perfil `F` con la misma calidad.

### Fase 3 — Memoria y streaming con presupuestos nativos (2–4 días)
**Problema:** para fidelidad queremos `stream_budget = 3976` (categorías nativas: texturas ~1029 MB) y `texture_detail` full/1 nivel abajo, pero hoy 1700 recorta texturas a ~434 MB; en 1.1.2 con 3976 y textura 2 niveles aparecieron 53 eventos de presión en 100 min. Además la caché de disco crece ~14 GB y la RAM de 16 GB va justa.
- Revisar `pager.rs`, `cardmem.rs`, `texevents.rs`, `mips.rs`, `wcdemand.rs`, `heapfeed.rs`, `regions.rs`: política de evicción/residencia (distancia, cobertura en pantalla, antigüedad), evitar copias duplicadas, re-stream asíncrono, `texture_hold`/`copy_budget`/`slab_reuse`/`unmap_evict`.
- Medir y contener la caché de disco (DStorage) y el working set/paginación en 16 GB (mimalloc, `COMPILE_RAM_LOW_MB`).
- **Aceptación:** perfil `F` con 0 eventos de presión de streaming en 10 min, sin texturas que descuadran/pop-in, VRAM dentro del target (~5035 MB), sin pérdida de FPS respecto del perfil `1700`.

### Fase 4 — Soft RT: GI, AO, sombras y reflejos con más fidelidad (4–8 días)
Con la GPU aún ociosa (1,9 ms/frame actual), gastar hasta ~10–16 ms/frame en luz sin tocar el cuello CPU:
- **4A — Luz indirecta (`ambient.rs`):** el stand-in actual promedia 64×36 y aplica en 160×90 sin oclusión real (por eso la sombra/techado se ve plano). Agregar GI aproximada por pantalla con profundidad/normales (rebote de lo iluminado por el sol), AO de contacto y estabilización temporal; conservar el estimador "stabilized" como base y sus modos F10.
- **4B — Sombras/oclusión con la rejilla nueva:** usar la rejilla de Fase 1 (más fina/frecuente) para AO y sombras suaves/penumbras y transición calle→interior; evitar el look "de juguete" sin luces falsas planas.
- **4C — Reflejos/especular:** mejorar `LARP_AMBIENT_SPECULAR`, espejos/reflejos sin cielo en interiores y transiciones día/noche; controlar ruido/parpadeo.
- **Aceptación:** comparación visual con capturas en los mismos encuadres (calle en sombra, interior, noche, reflejos) contra el look de consola/original; sin flicker nuevo; `F` sigue ≥30 fps con GPU <33 ms/frame; CPU extra despreciable; flags para volver al estimador anterior.

### Fase 5 — Cierre y releases por fase
- Cada fase que pase aceptación se mergea a `main`, se documenta en `docs/betteraura/` y se publica como pre-release (`v1.1.0-alpha.N`) con ZIP y SHA-256; al final `v1.1.0` con perfil `F` por defecto y `P` como opción.
- `v1.0.0` queda como fallback estable; todo cambio conserva GPL-3.0-or-later, créditos y fuente pública.

## 4. Reglas de trabajo
- Una variable por cambio; sin tuning a ciegas; flags de entorno y fallback para todo.
- No bajar calidad para "llegar" a las métricas: la meta es 30 fps **con** fidelidad.
- Cada cambio lleva: medición A/B, chequeo visual cuando toca luz/calidad, tests unitarios y commit chico.
- Si el techo real resulta ser el código del título (no el motor) aun con el overhead de BetterAura minimizado, se documenta y las únicas palancas de calidad se tocan con decisión explícita.

## 5. Riesgos
| Riesgo | Mitigación |
|---|---|
| Rejilla GPU: sincronización/layout distinto al que esperan los shaders | Mantener layout actual del bitset, tests de conteo, fallback CPU por env |
| Título cerrado y parcheado (subrender/hooks) | Cambios mínimos, flags, volver atrás con datos |
| RAM 16 GB / VRAM 6 GB con presupuestos nativos | Fase 3 antes de subir fidelidad visual; medir presión |
| Comparación visual subjetiva | Capturas fijas, mismo save/hora/clima, revisión lado a lado |
| Tiempos de build (LTO ~5 min incremental) | Agrupar cambios por tanda, no recompilar por cada línea |

## 6. Próximo paso inmediato (Fase 0)
1. Compilar `BetterAura-lab` con la instrumentación de `rtproxy` ya commiteada.
2. Crear `tools/betteraura/analyze-log.mjs` y los perfiles `F`/`P`.
3. Correr la línea base y cerrar `docs/betteraura/baseline.md`.

Después de eso, empezar Fase 1 por el cuello que marque `still_ms` vs `moving_ms`.
