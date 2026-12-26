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

### Medición lab3 (55,5 min, 134 muestras de juego)

| Métrica | lab2 | lab3 |
|---|---|---|
| FPS host p50 / p95 / p99 | 16,0 / 22,5 / 23,8 | **15,3 / 23,2 / 25,2** |
| `prep` medio | 8,0 ms | 8,4 ms |
| GPU | 0,03 ms | 0,01 ms |
| `draws`/frame | 4372 | 4535 |
| `hooks` (`with_state`) | 319,1 ms/frame · 141.916 llamadas | 301,9 ms/frame · 143.723 llamadas |
| `rtproxy` | 22,3 % de 1 núcleo | 15,6 % (`still` 10,8 %) |
| Hitches ≥500 ms | 6 (9,4 s) | 3 (6,3 s) |
| Presión de streaming | 0 | 0 |

**Desglose por tipo (lab3, media por frame de juego):**

| Tipo | ms/frame | llamadas/frame | µs/llamada |
|---|---|---|---|
| `dispatch` (incluye DispatchMesh) | 213,9 | 9.844 | 21,7 |
| `reset` | 28,3 | 1.023 | 27,7 |
| `draw` | 22,6 | 1.151 | 19,6 |
| `draw_indexed` | 14,1 | 700 | 20,2 |
| `table` | 11,0 | 62.029 | 0,18 |
| `constants` | 3,0 | 26.944 | 0,11 |
| `targets` | 2,8 | 568 | 4,9 |
| `pipeline` | 1,8 | 17.217 | 0,10 |
| `other` (DLSS/FSR) | 1,5 | 4,9 | 296,8 |
| `srv` | 1,4 | 18.270 | 0,08 |
| resto | ~1,5 | ~4.000 | <0,6 |

**Fases (lab3):** `bind_stages` **552,1 ms/frame** en 34.377 binds (~16 µs/bind) · `bind_head` 122,6 ms (~3,6 µs/bind) · `probe` 34,2 ms (solo draws directos, incluye prepare) · `prep` 5,2 ms · `input_buffers` 2,9 ms · `targets_used` 3,1 ms · `bind_tail` 6,1 ms.

**Lectura:**
- El costo está en **`State::bind`**, casi todo en el bucle por etapa (`bind_stages`), no en los setters de estado ni en `prep`. `dispatch` y `draw` directos pagan ~20 µs por bind.
- Hay ~34,4 mil binds/frame pero sólo ~11,7 mil hooks de draw/dispatch: **~20 mil binds/frame vienen de `ExecuteIndirect`** (el fps line sólo contaba los indirect *descartados*). El título graba decenas de miles de indirect draws/dispatches por frame; cada uno pasa por `execute_indirect → prepare_with/bind` fuera de `with_state`.
- `targets_same` sólo acertó 43 veces/frame (7,5 % de los `targets`), así que el fast path de lab3 es correcto pero chico.
- `rtproxy` sigue siendo CPU evitable (15,6 % de un núcleo, 90 % del costo en el relleno `still`).
- Las fases miden tiempo de pared por hilo, inflado por contención (8 hilos lógicos, 6 hilos de grabación + resto); sirven para repartir el costo, no como CPU pura.

**Lectura lab2:** el FPS no se va en `prep` sino en los hooks/bind (319 ms/frame repartidos) y en segundo lugar en `rtproxy`. Aun con overhead cero de AURA, el título solo deja ~18–20 fps: el objetivo es acercarnos al techo real, no prometer 30 mágicos.

### Medición lab4 (43,8 min, 50 muestras de juego) y subfases de `bind`

| Métrica | lab2 | lab3 | lab4 |
|---|---|---|---|
| FPS p50 / p95 / p99 | 16,0 / 22,5 / 23,8 | 15,3 / 23,2 / 25,2 | **18,3 / 20,3 / 20,3** |
| `hooks` juego (ms/frame · llamadas) | 319,1 · 141.916 | 301,9 · 143.723 | 299,0 · 143.066 |
| Hitches total / ≥500 ms | 236 / 6 | 119 / 3 | **16 / 3** |
| `pso` suma / máx | 10,3 s / 3,0 s | 5,1 s / 1,5 s | **2,3 s / 0,9 s** |
| `rtproxy` (% de 1 núcleo) | 22,3 % | 15,6 % | **10,3 %** |

> El p50 de lab4 (18,3) no es atribuible a las optimizaciones de lab4: el memo de listas de tablas **no acertó nunca** (0 hits) y el arreglo de `rtproxy` es chico; la diferencia con lab3 viene de la sesión/zona y de muchos menos hitches. Los `hooks` medios por frame quedaron casi iguales (299 vs 302 ms/frame).

**Fases de `bind` en lab4 (32.521 binds/frame; 49.386 etapas/frame):**

| Fase | ms/frame | µs por bind/etapa |
|---|---|---|
| `head_native` (heaps, root signature, PSO: llamadas nativas) | 106,5 | 3,27 µs/bind |
| `head_cache` (chequeos, caches, epochs) | 10,4 | 0,32 µs/bind |
| `bind_stages` (bucle por etapa) | **518,7** | 15,95 µs/bind |
| `bind_tail` | 2,7 | — |
| `probe` (solo draws directos, incluye prepare) | 35,4 | — |
| `prep` / `input_buffers` / `targets_used` | 4,6 / 2,4 / 2,9 | ~0,25 µs/prepare |

**Dentro de `bind_stages` (49.386 etapas):**

| Subfase | ms/frame | µs/etapa |
|---|---|---|
| `stage_pre` (chequeos, memoria) | 6,8 | 0,14 |
| `stage_tables` (listas de tablas) | **223,0** | 4,52 |
| `stage_promoted` (SRV/tablas/UAV/CBV promovidos + samplers) | **174,6** | 3,54 |
| `stage_userdata` (constantes raíz) | 21,7 | 0,44 |
| `stage_rootviews` (CBV/SRV raíz + promovidos CBV) | 78,4 | 1,59 |
| `stage_rootuavs` | 7,1 | 0,14 |

**Contadores de camino (media por frame de juego):**
- **44.351 fills** de tablas por frame, todos ligados a un bind; **18.399 rebinds** sin fill.
- 64.298 visitas a tablas: **20.775 paradas** (se reutiliza la lista) y **43.523 reconstruidas** (~68 %).
- Caché de tablas transitorias idénticas: **771 aciertos / 32.174 fallos (2,3 %)** → casi nunca sirve y paga hash+copia en cada reconstrucción.
- Caché de etapa promovida: **3.526 aciertos / 35.837 fallos (9,0 %)** → se revisa en lab5 (`promoted_lookup` vs resolución).
- `table_list_memo` de lab4: 2.398 almacenamientos, **0 aciertos** → se elimina en lab5.
- Reporte `tablefill` (último tramo de juego): 42.133 fills; 28.917 listas transitorias + 378 persistentes construidas (324.219 entradas, 101.678 vistas por bytes); 10.838 binds parados hicieron legibles 85.423 entradas; 18.654 listas “carry” con 83.911 entradas acarreadas y **0 listas sin cambios de palabra**; argumentos raíz enviados vs ya iguales: tablas 143.466/81.452, vistas 115.790/75.917, constantes 48.174/542.

### Medición lab5 (515 min de sesión, 66 muestras de juego) y desglose fino

> El log de lab5 quedó en `play.log.err` (el `play.log` sólo tiene la cabecera); el analizador lo lee igual.

| Métrica | lab4 | lab5 |
|---|---|---|
| FPS juego p50 / p95 / p99 | 18,3 / 20,3 / 20,3 | 17,3 / 21,7 / 23,0 |
| `hooks` juego (ms/frame · llamadas) | 299,0 · 143.066 | 275,4 · 133.489 |
| `draws`/frame | 4.560 | 4.239 |
| `head_native` / `head_cache` | 106,5 / 10,4 | 102,7 / 10,4 |
| `bind_stages` | 518,7 (32.521 binds) | 521,4 (31.656 binds) |
| `stage_tables` | 223,0 | 208,8 (40.969 stands) |
| `rtproxy` | 10,3 % de 1 núcleo | 6,4 % |

**Subfases nuevas de lab5 (media ms/frame de juego):**
- `stage_tables` 208,8 = **`table_stand` 164,3** (de eso `table_records` 25,6) + 44,5 ms de validación/colocación fuera de `stand`.
- `promoted_lookup` 12,5 · `promoted_srv` 24,6 · **`promoted_views` 148,0** · `promoted_samplers` 5,6.
- `stage_userdata` 20,1 · `root_cbv` 7,8 · `root_srv` 40,2 · `promoted_cbv` 34,3 · `stage_rootuavs` 5,4.
- Caché de etapa promovida: 2.351 aciertos / 34.396 fallos (6,4 %).
- La caché transitoria off (lab5) no mostró mejora medible por tabla: `stage_tables` por tabla reconstruida fue 5,12 µs (lab4) vs 5,10 µs (lab5); la diferencia de ms totales siguió la baja de carga (−6,4 % de fills). El valor de lab5 es el desglose: los dos grandes bloques son **`table_stand` (164 ms)** y **`promoted_views` (148 ms)**.

### Medición lab6 (corridas propias, 25/12) y lab7
Corridas hechas por mí sobre `BetterAura-lab6` (mismo guardado del puente; el arranque en tibio tarda ~6 min hasta el mundo):
- **Con `profile_hooks=on`** (63 muestras de juego, ~3.024 draws/frame): p50 **20,2** fps; `bind` = `head_replay` 21,6 + `head_native` 71,5 + `head_cache` 8,8 + `bind_stages` 451,0 + `bind_tail` 2,3 ms/frame (24.817 binds). Etapas 35.810:
  - `stage_tables` 182,8 = **`table_stand` 148,6** (`table_records` 20,9 · `table_entries` 3,1 · `table_put` 3,2 · loop/`list_entry` ~121,4) + 34,2 fuera de `stand`;
  - `promoted_*` 169,3 en total: **`promoted_table_srv` 60,2 + `promoted_bundle` 47,6** + `promoted_table_uav` 6,5 + `promoted_views` 21,6 + `promoted_srv` 20,5 + `promoted_lookup` 9,9 + samplers 3,0;
  - `root_srv` 33,3 · `promoted_cbv` 27,6 · `stage_userdata` 16,7 · `root_cbv` 5,7 · `stage_rootuavs` 4,3 · `stage_pre` 5,4.
  - **`promoted_table_calls` 346.966/frame** (~0,39 µs/llamada) y **`promoted_fallback_calls` sólo 1.409 (0,4 %)** → la optimización de lab6 (sacar `Box<View>` en el fallback) tocó <0,5 % de las llamadas: **sin mejora medible**. `table_srv_slot_hits` 1.002 / `misses` 407.
  - Reporte `tablefill` (22 frames): 20.936 fills; 14.758 listas transitorias + 351 persistentes (200.320 entradas; 48.138 por bytes); 8.818 listas carry con 35.422 entradas acarreadas y 301 en su lugar.
- **Corrida limpia (`profile_hooks=off`)**: 43 muestras, p50 **19,8**, media 19,7, p95 22,2, 4.074 draws/frame, prep 7,6 ms, hitches 4, `rtproxy` 4,1 % de un núcleo. En el mismo sitio, con perfilado daba ~20,4–21,5 fps (el perfilado cuesta ~1–1,5 fps); cuando la escena subió a ~7.000 draws bajó a 13–14 fps.
- **Prueba `LARP_CBV_SCRATCH_REUSE=1`** (35 muestras, 4.234 draws): `promoted_cbv` por etapa **0,771 → 0,653 µs (−15 %)**; `stage_userdata` igual; no hubo crash.

**lab7 (en construcción):**
- **Optimización real:** `LARP_CBV_SCRATCH_REUSE` pasa a **on por defecto** (`=0/off/false` lo apaga): revalida los CBV en scratch entre epochs indirectos si el rango está intacto y no hay escritura GPU pendiente; medido −15 % en `promoted_cbv`. Queda como A/B para confirmar que no hay constantes viejas visibles.
- **Instrumentación para atacar los dos grandes:**
  - `table_list_entry` (tiempo del `list_entry` dentro de `table_stand`) y contadores `stand_bytes` / `stand_list_entry`;
  - `memo_hits` / `memo_misses` de `StagedMemo` (todos los llamadores);
  - resultado de `probe_or_take` en vistas promovidas: `probe_quick` / `probe_fast` / `probe_slow` (más `promoted_fallback_calls`).
**lab7 medido (54 muestras, 3.640 draws/frame):** p50 17,1 · p95 18,4 · media 16,8; `hooks` 310,9 ms/frame. `table_stand` 191,0 (records 24,8 · entries 3,9 · put 4,2 · **`table_list_entry` 86,2 en 168.451 llamadas (0,512 µs)** · resto ~72). `promoted_table_srv` 65,5 + `promoted_bundle` 59,7 + `promoted_table_uav` 8,5 + `promoted_views` 26,2; `root_srv` 50,7; `promoted_cbv` 32,1 (0,70 µs/etapa; −9 % vs lab6 sin CBV reuse); `head_native` 86,9.
- **Vistas promovidas:** 402.011 llamadas/frame; `probe_quick` 10.587, **`probe_fast` 129.103**, `probe_slow` 1.996; fallback real 2.431 (0,6 %). `StagedMemo`: 286.914 aciertos / 300.618 fallos (48,8 %). El camino dominante es `ProbeOrTake::Fast`: el descriptor ya está en staging, pero la lista actual todavía no lo marcó listo → hace `readable(...)` (registra refresh/defer) + `seen.made_ready`; es trabajo por lista.

**lab8 (en construcción):**
- **Optimización real:** memo de resolución de **root SRV** por `(compute, slot)` en `State`: si dirección, tamaño, bias, lista, época de refresh, frame y `buffer_seq` no cambiaron, devuelve la misma GPU VA sin `memo.find_ref`, `refresh_root_srv` (`defer_exact` con lock+hash) ni `gpu()/offset()`; llama `used_again()` sobre el shadow guardado para conservar el efecto de `find_ref`. Objetivo: `root_srv` 50,7 ms/frame.
**lab8 medido (35 muestras, 5.688 draws/frame — escena pesada):** p50 12,6 · media 13,0; `table_stand` 245,1 (`table_list_entry` 105,9 ms en 205.544 llamadas = 0,515 µs), `promoted_table_srv` 84,8 + `promoted_bundle` 86,8 ms con 523.476 llamadas, `root_srv` 58,6 ms, `promoted_cbv` 44,6. **`root_srv_memo_hits` 594 vs `misses` 23.501 (2,5 %): el memo de root SRV casi nunca acierta** (cada bind/lista resuelve sus root SRV con contexto distinto) → se elimina en lab9.

**lab9 (en construcción):**
- Se **quita el memo de root SRV** (código, campo y contadores) por no aportar; se mantiene `LARP_CBV_SCRATCH_REUSE` on por defecto y el resto de lo ganado.
- Build de consolidación; la corrida de control se hará con `profile_hooks=off` y se probará `subrender_workers=5` (5 hilos de grabación, sin el hilo extra de AURA) contra `auto` (6) para ver si conviene en 4C/8T.

**lab9 medido (corridas propias + usuario, `profile_hooks=off`):**
- Con `subrender_workers=5`: tramo de manejo 00:11:45–00:14:35 (26 muestras, 4.783 draws medias): p50 12,9 · media 13,7 · `prep` 13,7 ms.
- Con `subrender_workers=auto` (6 hilos, mismo exe): tramo 00:23:00–00:25:15 (26 muestras, **5.932 draws medias**, pico 7.893): p50 13,6 · media 13,9 · `prep` 10,7 ms; franja 5k–6,5k p50 13,6 vs 12,6 y 6,5k–9k p50 12,3 vs 10,3. **auto (6 hilos) rinde igual o mejor con ~24 % más de draws** → se deja `auto`.
- `rtproxy` en la zona nocturna de manejo: 195 grids en 175 s, 24,2 s de CPU de grid + 4,3 s de bottoms = 16,3 % de un núcleo; **`still_ms` 14,6 s (122 still grids, ~120 ms cada uno)**, `moving_ms` 8,8 s. Rehacer la capa de estáticos cada ~12 m de avance es el costo dominante.

**lab10 medido (corrida del usuario, 261 s de juego, 444 grids):** p50 18,3 fps a 3.070 draws medias (`profile_hooks=off`, `workers=6`). **`still_reused=0` en los 180 rebuilds de `still`**: la optimización no se activó nunca porque `gone>0` casi siempre (autos/peatones que estuvieron quietos un top y se mueven al siguiente) y el código exigía `gone==0`. `grid_fill` 14,8 s (5,7 % de un núcleo), `still_ms` 11,3 s, `moving_ms` 2,9 s. Sin errores; después de 01:02:26 el log sólo muestra el menú de pausa (88 draws, 30 fps) hasta cerrar.

**lab11 medido (16,7 min de juego, 189 muestras, 3.741 draws medias):** p50 19,8 · p95 20,6 · media 18,8 · mín 10,8; `prep` 6,9 ms; bandas: 3k–5k p50 19,9 (n=164), 5k–6,5k 14,5 (n=12), 6,5k–10k 13,3 (n=11). **`still_reused=403` de 426 `still` grids (94,6 %)**: la optimización ahora sí corre. `rtproxy` en el tramo: grid fill 49,9 s / 1000 s = **5,0 % de un núcleo** (`still` 32,0 s = 3,2 %, `moving` 13,9 s = 1,4 %), 1760 grids. Costo por `still`: mediana **25,2 ms** por reusado (vs 48–100 ms de rebuild completo), pero p90 230 ms y picos de 1–1,4 s por grid cuando el desplazamiento es grande (01:39:24–40: `ms_a_grid` 1062/472/345 ms, `still_ms` 2–2,8 s por reporte) o hay muchos `added` (637/585). Esos picos coinciden con hitches de 331/573/518 ms (01:39:44–54; el de 518 ms con `present_ms` 457, sin disco/pipelines/memoria como sospechosos).

**lab12 medido (corrida del usuario, ~3,5 min de juego en dos ratos, 44 muestras, 5.649 draws medias):** p50 14,6 · media 13,7 · mín 9,3 (a 7.923 draws); `prep` 8,6 ms. `rtproxy` en las ventanas de juego: 24,6 s de grid fill en 235 s = **10,5 % de un núcleo** (`still` 16,8 s = 7,2 %, `moving` 6,6 s = 2,8 %); 403 grids, 166 still grids, `still_reused=86` (la otra mitad cayó a rebuild completo por el guard), franjas 1,39 M celdas, fantasmas 2,26 M. Sin hitches ≥150 ms jugando. Sin mejora perceptible de FPS (esperable: rtproxy es ~0,1 núcleo).

**lab16 (en construcción) — forma en la cara/personajes (`ambient.rs`):**
- Diagnóstico lab15 (captura de Jason de frente en calle al atardecer, `lab15-now3.png` / `lab15-jason-face.png`): cara gris-marrón uniforme, sin luz en frente/patillas ni sombra bajo nariz/barbilla; el relleno `sky_fill` era casi uniforme (SSAO 0.32/0.9 m demasiado grueso para rasgos de 2–5 cm, sin gradiente por normal).
- **Gradiente hemisférico por normal**: en `raise`, normal a mundo con los ejes de cámara; `upness = saturate(0.5 + 0.5*n_world.z)`; `sky_dir = lerp(0.60, 1.25, upness)`, `ground_dir = lerp(1.0, 0, upness)`; con voxels `sky_fill = (held*sky_here*sky_dir + bounce_share*bounce_here*bounce_col*(0.5+ground_dir)) * sky_share * level`; sin voxels `held*sky_share*level*lerp(0.85, 1.15, upness)`.
- **SSAO de 3 anillos**: 8 taps a 0.12 m (peso 3, para nariz/cuencas/contactos), 8 a 0.36 m (peso 1.5) y 8 a `ssao_reach` (peso 1).
- Tests unitarios 29 OK (shader compila). Aún sin medir en juego.

**lab15 (en construcción) — Oclusión ambiental visible y rebote cálido (`ambient.rs`, `rtproxy.rs`):**
- Diagnóstico lab14 (captura en senda peatonal bajo sombra grande): el relleno de cielo uniforme dominaba (`sky_fill` no pasaba por AO), los rayos de visibilidad arrancaban a ~0.6–1 m (no veían cordón/pies) y el grid incluía móviles (Jason se auto-ocl uía) → sombra plana sin AO perceptible.
- **SSAO por profundidad en `raise`** (resolución de píxel, 2 anillos de 8 taps: 0.32 m y `ssao_reach`=0.9 m; `ssao_gain`=1.8) usando `seen()` y la normal de profundidad; multiplica **todo** el ambiente (estimación, calle, relleno de cielo y piso). Constantes `ssao_gain`/`ssao_reach` (reemplazan `vis_pad0/1`; WORDS sigue 54). Knobs `LARP_AMBIENT_SSAO=1.8`, `LARP_AMBIENT_SSAO_REACH=0.9`.
- **Rejilla sólo-estáticos para la visibilidad** (`rtproxy.rs`): segundo anillo de 3 buffers con la capa `still` (sin instancias móviles), publicado junto al grid normal y con el mismo `shift`/header; `voxels_static_address()` se bindea en el root SRV t2 del pase de ambiente. Las sombras del sol siguen usando el grid completo (móviles incluidos). Jason/autos ya no se auto-ocluyen.
- **Rebote más cálido**: el término `bounce` mezcla el color del cielo con la luz de calle/lejana (`0.5*(held_sky + cells[OUTDOORS])`) y todo el `sky_fill` va por `ao`.
- Tests: 29 unit ambient + 19 GPU `on_a_card` + 12 rtproxy OK.

**lab14 (en construcción) — rebote con forma: visibilidad de cielo/AO desde los vóxeles en GPU (`ambient.rs`):**
- Nuevo pase compute `visibility` (160×90 puntos, 16 rayos hemisféricos ponderados por coseno, paso 0.25 m, alcance 10 m) contra la rejilla de vóxeles publicada (root SRV t2): guarda por punto `sky_vis`, `AO` (alcance 2 m, fuerza 0.65) y `bounce` (fracción de rayos que chocan con superficie cercana) en `cells[VIS..]`. `raise` interpola esos valores con los mismos 4 puntos y pesos por profundidad que la luz y: multiplica la estimación de pantalla por AO, la luz de calle por AO, y el relleno de cielo por `sky_vis + 0.35·bounce` (en vez de uniforme).
- Constantes nuevas en `Set` (WORDS 38→54): ejes de cámara (`rtproxy::camera_axes`: right, up, back; forward=-back), `sky_reach`, `ao_reach`, `ao_strength`, `bounce_share`, `voxels_ready`; parámetro raíz SRV extra (t2) para los vóxeles; `Pass::visibility`. Si el pase no corrió (`voxels_ready=0` o celdas `VIS` sin escribir con w>0.5), `raise` queda como lab13. Knobs por env (si el lanzador los exporta): `LARP_AMBIENT_SKY_REACH=10`, `LARP_AMBIENT_AO_REACH=2`, `LARP_AMBIENT_AO_STRENGTH=0.65`, `LARP_AMBIENT_BOUNCE=0.35`.
- Tests: 29 unitarios + 19 GPU `ambient::on_a_card` pasan (el pipeline `visibility` compila en `make()`).

**lab13 (implementado, no desplegado — se pasó directo a lab14) — luz de sombra/interiores (`ambient.rs`):**
- Síntoma: en sombra sin nada iluminado en pantalla o interiores sin lámpara visible, el estimador (que sólo promedia la radiancia visible) cae al piso mínimo (0.03) y se ve plano/oscuro; no hay rebote de cielo.
- **Mejora:** `mean` promedia ahora también el **color RGB del cielo** (celdas con profundidad ≥999) y lo guarda suavizado en `cells[RULE].yzw` (`take = saturate(dt*3)*saturate(sky_fraction/0.05)`; sin cielo a la vista decae con τ=45 s). `raise` y `reflect_light` usan `held_sky * sky_share * level` como piso: `sky_share` = 1,4 en calle abierta y 0,28 bajo techo (`covered=0.2` v16). `without_depth`/`bound_light` reciben el mismo `sky_share`.
- Tests: 29 unitarios + 19 GPU (`on_a_card`) pasan, incluido `the_passes_compile`. `LARP_AMBIENT_SKY=0` apaga el relleno.

**lab12 (en construcción):**
- **Guard de costo en el reuso:** si `celdas de franjas + celdas de cajas fantasma > 1/4` de la rejilla, no reusa y hace el rebuild completo (antes sólo comparaba las cajas fantasma contra 1/2). Contadores nuevos `still_shift_cells` / `still_ghost_cells` en el reporte y el analizador. Objetivo: eliminar los picos de 1–1,4 s dejando el rebuild completo (~230 ms) y mantener el reuso barato (mediana 25 ms) en manejo normal.

**lab11 (en construcción):**
- **Fix real sobre lab10:** el reuso por desplazamiento ya no exige `gone==0`. Las instancias que dejan la capa `still` se recuerdan en `Layers::gone_old` (turn, blas, home en la rejilla vieja); al rehacer con shift se calcula la caja de celdas de cada una (`ghost_box`, esfera envolvente del bottom), se limpia esa caja (`clear_box`, máscara por filas) y se rellena con las instancias que siguen quietas recortadas a esa caja (`fill_at_clip`), más las franjas nuevas (`fill_strips`) y las que nunca tuvieron celdas (`add`). Si la suma de cajas supera media rejilla o el salto no entra, cae al rebuild completo. `still_reused` debe subir en manejo; `still_ms` y el % de `rtproxy` deberían bajar contra lab10/lab9. Test `what_leaves_its_place_is_not_left_behind` ahora ejercita reuso + limpieza de fantasma y pasa; los 12 tests de rtproxy OK.
- **lab10 (en construcción):**
- **Optimización real (`rtproxy.rs`):** al rehacerse la capa `still` (avance de cámara o antigüedad), en vez de limpiar y re-voxelizar todos los estáticos, se **desplaza la rejilla anterior por celdas enteras** (`shifted`, 2 capas, bitset 128×128×64) y el `offset` se guarda como resto fraccional exacto (misma retícula, sin pérdida de alineación). Sólo se rasterizan las franjas nuevas que la rejilla vieja ya no cubre (`fill_strips`, hasta 6 cajas disjuntas con `place` recortado a `Clip` + poda por runs) y las instancias nuevas (`add`). Si algo de la capa se movió/desapareció (`gone>0`) o el salto sale de la rejilla, se hace el rebuild completo de siempre. `reaches_grid` recalcula el bool `cells` de las instancias guardadas para mantener `placed`/`gone` exactos. Interruptor `LARP_RT_STILL_REUSE=0` para A/B y fallback. Contador `still_reused` en el reporte de rtproxy y en el analizador. Tests: `shifting_a_grid_moves_cells_by_whole_steps` + el test de consistencia de 40 pasos comparando contra llenado completo (pasa).
- **Medición esperada:** `still_ms` (14,6 s / 175 s) debería caer fuerte en manejo; `rtproxy` total < 10 % de un núcleo. A/B limpio con `LARP_RT_STILL_REUSE=0` vs default sobre la misma ruta.

### Protocolo de prueba (laboratorios)
1. Cada build nuevo va a su propia carpeta `BetterAura-labN\BetterAura`, copiando saves y `game-dir.txt` del laboratorio anterior, sin `cache-betteraura\pipelines` (el manifiesto liga el hash del exe; copiarlo dispara ~83k pipelines a compilar) y conservando `dstorage`/`shaders`.
2. Primera entrada en frío: dejar que compile los pipelines que el mundo pide; después jugar normal 10–15 min por la misma zona/ruta.
3. Analizar `logs\play.log` (o `logs\old\play-completo-*.log`) con `node tools\betteraura\analyze-log.mjs`.
4. Un cambio por build, con mediana A/B contra la build anterior; las métricas de `hooks` incluyen el costo del cronómetro cuando `profile_hooks=on`, así que el A/B final de FPS se hace con `profile_hooks=off`.
5. No tocar `BetterAura-windows` ni los saves del usuario durante el test; nunca correr el juego mientras se compila o analiza.

## 2. Fases

### Fase 1A — Hot path de traducción/submission (en curso: lab4)
**Datos (lab3):** el costo está en `bind_stages` (~16 µs/bind × 34,4 mil binds/frame); ~20 mil binds/frame son `ExecuteIndirect`, fuera de `with_state`. Los setters de estado son baratos (µs/call 0,1–0,2).
- **lab3 (medida):** desglose por tipo de hook y fases del draw/bind; fast path `set_targets` (acertó 26–43/frame: chico).
- **lab4 (medida):** subfases de `bind` y contadores de camino (ver tabla arriba). El memo de `stage_lists` no acertó nunca; `rtproxy` con 1 hilo llena directo.
- **lab5 (medida):** caché transitoria off por defecto; sin mejora medible por tabla (5,10 vs 5,12 µs). Desglose fino: `table_stand` 164,3 ms (de `stage_tables` 208,8) y `promoted_views` 148,0 ms; `promoted_cbv` 34,3; `root_srv` 40,2.
- **lab6 (en construcción):**
  - **optimización real:** quitar las asignaciones `Box<View>` (clone de ~128 B + malloc/free) en `promoted_table_view_fallback` y `list_entry_non_staged`, usando `Option<View>` en pila / `Option<&View>`; quitar `#[cold]` de esas dos funciones que resultan calientes en este título;
  - instrumentación: `head_replay`, `table_entries`, `table_put`; `promoted_table_srv` / `promoted_bundle` / `promoted_table_uav`; contadores `promoted_table_calls`, `promoted_fallback_calls`, `table_srv_slot_hits/misses` para dimensionar el fallback y la caché de slots por lista.
- **Siguiente (lab7):** con lab6, atacar `table_stand` (entries/loop/put, `list_entry`) y/o `promoted_views` según el reparto; probar el A/B limpio con `profile_hooks=off` cuando la ganancia acumulada lo justifique.
- **Aceptación:** bajar de forma clara `bind_stages` y el FPS p50 en juego real; sin cambios visuales; el A/B final de FPS se valida con `profile_hooks=off`.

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
