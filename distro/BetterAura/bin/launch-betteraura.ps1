# BetterAura: port pessoal baseado no AURA v1.1.5 / VODKA 0.8.0 (GPL-3.0-or-later).
# Abre o jogo com o motor BetterAura (aura.exe compilado do fonte, com o parche de listas diferidas para 4C/8T)
# e o ray tracing em software (sem preto/branco nas GTX 16).
# Motor e runtimes em engine\, cache em cache-betteraura\, saves e settings.ini (F10) em data\, log em logs\play.log.
param([switch]$Intro, [switch]$SeriesS, [switch]$Leve)
$ErrorActionPreference = 'Stop'
$bin = $PSScriptRoot
$here = Split-Path -Parent $bin
$engine = Join-Path $here 'engine'
$exe = Join-Path $engine 'betteraura.exe'
if (-not (Test-Path $exe)) { throw "motor nao encontrado: $exe" }

$gameFile = Join-Path $here 'game-dir.txt'
if (-not (Test-Path $gameFile)) { throw 'no game-dir.txt: run bin\configure.cmd first' }
$gameDir = (Get-Content $gameFile -TotalCount 1).Trim()
$title = Join-Path $gameDir 'game_scarlett_master.exe'
if (-not (Test-Path $title)) { throw "no game at ${title}: run bin\configure.cmd again" }

# options.ini: frame_rate e stream_budget (os mesmos do larp)
$ini = Join-Path $here 'options.ini'
$opt = @{ frame_rate = '30'; stream_budget = '1700'; dyn_lod = '15,19,0.5,0.5'; voxel_grid = 'auto'; card_preset = 'auto'; slab_reuse = 'on'; copy_budget = 'on'; texture_hold = 'on'; unmap_evict = 'off'; async_log = 'on'; light_trace = 'off'; profile_hooks = 'off'; in_world_pipeline_workers = 'auto'; subrender_workers = 'auto'; ambient_slow_weight = ''; ambient_edge_falloff = ''; ambient_slew_up_tau = ''; ambient_slew_down_tau = ''; ambient_cap_ev = ''; ambient_sample_mode = ''; ambient_street_back = ''; ambient_street_top = ''; ambient_street_leap = ''; ambient_sky_cap_ev = '' }
if (Test-Path $ini) {
    foreach ($line in Get-Content $ini) {
        $t = ($line -replace '[;#].*$', '').Trim()
        if (-not $t) { continue }
        $k, $v = $t -split '=', 2 | ForEach-Object { $_.Trim().ToLowerInvariant() }
        if ($null -ne $v -and $opt.ContainsKey($k)) { $opt[$k] = $v }
    }
}

# --- Placas de 4 GB (GTX 1650, RTX 3050 Laptop): os numeros do README, medidos numa GTX 1650, entram sozinhos
#     no lugar dos de fabrica. Um valor que voce mudou no options.ini nao e tocado; card_preset = off desliga tudo.
try {
    $vram = 0
    foreach ($a in Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*' -ErrorAction SilentlyContinue) {
        $m = $a.'HardwareInformation.qwMemorySize'
        if ($m -is [byte[]]) { $m = [BitConverter]::ToInt64($m, 0) }
        if ($m -gt $vram) { $vram = $m }
    }
    if ($opt['card_preset'] -ne 'off' -and $vram -gt 0 -and $vram -le 4.5GB) {
        if ($opt['frame_rate'] -eq '60') { $opt['frame_rate'] = '30' }
        if ($opt['stream_budget'] -in '1700', 'default') { $opt['stream_budget'] = '1100' }
        if ($opt['dyn_lod'] -in '15,19,0.5,0.5', '15,19,0.6,0.8') { $opt['dyn_lod'] = '15,19,0.5,0.65' }
        Write-Host 'BetterAura: placa de ate 4 GB, ajuste proprio ligado / card of up to 4 GB, its own preset is on'
    }
} catch { }

# Sem o Visual C++ o motor nem abre: diz isso no log, que o launcher mostra
if (-not (Test-Path "$env:SystemRoot\System32\vcruntime140_1.dll") -or -not (Test-Path "$env:SystemRoot\System32\msvcp140.dll")) {
    $msg = 'BetterAura: falta o Visual C++ 2015-2022 x64. Instale-o (https://aka.ms/vs/17/release/vc_redist.x64.exe). / Visual C++ 2015-2022 x64 is missing.'
    New-Item -ItemType Directory -Force (Join-Path $here 'logs') | Out-Null
    $msg | Out-File -Encoding utf8 (Join-Path $here 'logs\play.log')
    throw $msg
}

Get-ChildItem env:LARP_* | ForEach-Object { Remove-Item "env:$($_.Name)" }
$env:LARP_GAME_DIR = $gameDir
$env:LARP_CACHE_DIR = Join-Path $here 'cache-betteraura'
$env:LARP_DATA_DIR = Join-Path $here 'data'
# Mods (.dll/.asi) na pasta mods daqui
$env:LARP_MODS_DIR = Join-Path $here 'mods'
$env:LARP_FRAME_RATE = $opt['frame_rate']
# --- Runtimes do motor (sem eles o FSR nao carrega e o jogo roda sem upscaler)
$env:LARP_DLSS_PATH = Join-Path $engine 'dlss'
$env:LARP_FSR_PATH = Join-Path $engine 'fsr'
$env:LARP_XESS_PATH = Join-Path $engine 'xess'
$env:LARP_STREAMLINE_DIR = Join-Path $engine 'streamline'
$env:LARP_SHADER_REPLACE = Join-Path $engine 'shader-replace'

# --- Ray tracing em software (GTX 16 nao tem RT): imagem certa, sem preto/branco.
#     -Leve: pula os passes de RT (mais FPS, mas volta parte do preto/branco).
if ($Leve) { $modeName = 'leve' } else { $modeName = 'completo'; $env:LARP_SOFT_RT = '1' }
# Sem granulado branco em janelas, portas e moveis nem nevoa dentro de casa (PR 55, por KevinVenancio)
if (-not $Leve) { $env:LARP_SOFT_RT_PRIMARY_GATHER_NEUTRAL = '1' }
$env:LARP_SOFT_RT_MISS = '1'
# --- Luz sem RT (do Darner, por TrustNo1): luz estimada pela propria imagem, nevoa limitada,
#     reflexo sem ceu dentro de casa, luz nos espelhos
#     LARP_AMBIENT = parte da luz estimada (1.0 = toda; padrao do motor 0.8): mais luz nas sombras e interiores
$env:LARP_AMBIENT = '1.0'
$env:LARP_AMBIENT_AIR = '1'
$env:LARP_AMBIENT_ALPHA = '1'
$env:LARP_MIRROR_AMBIENT = '1'
$env:LARP_AMBIENT_SPECULAR = '1'
$env:LARP_AMBIENT_SPECULAR_FILL = '1'
# Luz do ceu na sombra da rua (0 a 2): suba se a sombra ainda estiver escura, desca se ficar clara demais
$env:LARP_AMBIENT_SKY = '1.4'
# Sem contorno verde ou arco-iris no mato perto da agua
$env:LARP_AMBIENT_CHROMA_SCRUB = '1'
# --- Grade da cena: sombras do sol nos interiores, ceu na sombra da rua, minimo de luz nos quartos.
#     Ligada em todos os processadores; ate 12 threads o motor usa uma versao mais leve. voxel_grid = off desliga
$grid = $opt['voxel_grid']
if ($grid -ne 'off') { $env:LARP_SOFT_RT_VOXELS = '1' } else { $env:LARP_RT_PROXY = '0' }
# --- Distancia de detalhe automatica (meta 15-19 fps, entre 0.5 e 0.5)
$env:LARP_DYN_LOD = $opt['dyn_lod']
# --- Luz estabilizada (F10 > Picture > Indirect light): os numeros do options.ini; vazio e o do motor
foreach ($k in @{ ambient_slow_weight = 'HOLD'; ambient_edge_falloff = 'RIM'; ambient_slew_up_tau = 'RISE'; ambient_slew_down_tau = 'SINK'; ambient_cap_ev = 'SLACK'; ambient_sample_mode = 'SAMPLE'; ambient_street_back = 'STREET_BACK'; ambient_street_top = 'STREET_TOP'; ambient_street_leap = 'STREET_LEAP'; ambient_sky_cap_ev = 'SKY_CAP' }.GetEnumerator()) {
    if ($opt[$k.Key]) { Set-Item "env:LARP_AMBIENT_$($k.Value)" $opt[$k.Key] }
}
# --- Log: escrito por uma thread propria (async_log = off volta ao modo antigo); travada so a partir de 100 ms
if ($opt['async_log'] -eq 'off') { $env:LARP_SYNC_LOG = '1' }
$env:LARP_HITCH_MS = '100'
# --- Memoria da placa: reaproveita o espaco das copias pequenas que ja foram soltas. slab_reuse = off volta ao modo antigo
if ($opt['slab_reuse'] -eq 'off') { $env:LARP_COPY_SLAB_REUSE = '0' }
# --- Memoria da placa: as copias param de crescer quando a placa passa do limite (crash 0x887A0006 em placas de 6 GB). copy_budget = off volta ao modo antigo
if ($opt['copy_budget'] -ne 'off') { $env:LARP_COPY_SLAB_BUDGET = '1' }
# --- Crash 0x887A0006 dentro de construcoes: uma textura nova espera a placa terminar os quadros anteriores (texture_hold),
#     e a que o jogo soltou nao sai da placa na hora (unmap_evict = off)
$env:LARP_VIEW_AGE = if ($opt['texture_hold'] -eq 'off') { '0' } else { '1' }
$env:LARP_PLACED_UNMAP_EVICT = if ($opt['unmap_evict'] -eq 'on') { '1' } else { '0' }
# --- Streaming: figurantes ficam com o orcamento do jogo; texturas mantidas 64 MB
$env:LARP_STREAM_KEEP_SMALL = '128'
$env:LARP_KEPT_MIPS_MB = '64'
# --- Pipelines: 8 trabalhadores durante o jogo (12 enchia a RAM de 16 GB e o Windows ia pro disco)
$env:LARP_PIPELINE_WORKERS = '8'
$env:LARP_COMPILE_RAM_LOW_MB = '1024'
# --- Tuning experimental (BetterAura Fase 1):
#     profile_hooks = on mede o tempo dentro das chamadas de lista gravadas (log: hooks X ms/frame)
#     in_world_pipeline_workers = auto (1 em 8 threads) ou 2/3: compilacao de pipelines durante o jogo
#     subrender_workers = auto (6 em ate 12 threads), 5 (o titulo sozinho) ou 7/8
if ($opt['profile_hooks'] -eq 'on') { $env:LARP_PROFILE_HOOKS = '1' }
if ($opt['in_world_pipeline_workers'] -ne 'auto') { $env:LARP_IN_WORLD_PIPELINE_WORKERS = $opt['in_world_pipeline_workers'] }
if ($opt['subrender_workers'] -ne 'auto') { $env:LARP_SUBRENDER_WORKERS = $opt['subrender_workers'] }
# --- Cache de leitura do jogo limitado a 20 GB no disco (antes podia crescer ate 256 GB)
$env:LARP_DSTORAGE_CACHE_GB = '20'

# --- Memoria: RAM + arquivo de paginacao abaixo de 32 GB fecha o jogo ou deixa texturas sem carregar.
try {
    $os = Get-CimInstance Win32_OperatingSystem
    $commitGb = [math]::Round($os.TotalVirtualMemorySize / 1MB)
    if ($commitGb -lt 32) {
        Write-Warning ("BetterAura: RAM + arquivo de paginacao = $commitGb GB. O jogo precisa de 32 GB ou mais (40 recomendado): " +
            "aumente o arquivo de paginacao (Sistema > Sobre > Configuracoes avancadas > Desempenho > Memoria virtual). " +
            "RAM + page file = $commitGb GB; the game needs 32 GB or more (40 recommended): raise the page file.")
    }
} catch { }


$logs = Join-Path $here 'logs'
New-Item -ItemType Directory -Force $env:LARP_CACHE_DIR, $env:LARP_DATA_DIR, $logs | Out-Null
$log = Join-Path $logs 'play.log'
# --- Gravador da luz: um arquivo por sessao, so com os momentos em que a imagem salta (ou F9). light_trace = off desliga
if ($opt['light_trace'] -ne 'off') { $env:LARP_LIGHT_TRACE = Join-Path $logs ("luz-{0:yyyyMMdd-HHmmss}.csv" -f (Get-Date)) }
# --- Room light units: a referencia medida com F9, guardada entre sessoes
$env:LARP_ROOM_LIGHT_REF = Join-Path $env:LARP_DATA_DIR 'room-light-ref.txt'
# O log de cada sessao fica em logs\old com a data do fim dela. Se a janela foi fechada antes da copia
# do fim, a copia e feita aqui, na abertura seguinte, antes que este play.log seja escrito por cima.
$old = Join-Path $logs 'old'
New-Item -ItemType Directory -Force $old | Out-Null
function Save-PlayLog([string]$name) {
    if (-not (Test-Path -LiteralPath $log)) { return }
    if (Test-Path -LiteralPath "$log.err") {
        Get-Content -LiteralPath "$log.err" | Add-Content -LiteralPath $log
        Remove-Item -LiteralPath "$log.err"
    }
    $file = Get-Item -LiteralPath $log
    if ($file.Length -eq 0) { return }
    $stamp = $file.LastWriteTime.ToString('yyyyMMdd-HHmmss')
    if (Get-ChildItem -LiteralPath $old -Filter "play-*-$stamp.log") { return }
    Copy-Item -LiteralPath $log -Destination (Join-Path $old "play-$name-$stamp.log")
}
try { Save-PlayLog 'anterior' } catch { Write-Warning "log da sessao anterior nao copiado: $_" }
Set-Location $engine

$args_ = @('run', "`"$title`"", '--execute')
if ($SeriesS) { $args_ += @('--console', 'series-s') }
if ($opt['stream_budget'] -ne 'default') { $args_ += @('--stream-budget', $opt['stream_budget']) }
$args_ += '--'
if (-not $Intro) { $args_ += '-skipToIIS' }
Write-Host "BetterAura ($modeName) - jogo: $title"
Write-Host "options.ini: $($opt['frame_rate']) fps, stream budget $($opt['stream_budget'])"
Write-Host "log: $log"
$p = Start-Process -FilePath $exe -ArgumentList $args_ -NoNewWindow -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError "$log.err"
$null = $p.Handle
try { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal } catch { }
$p.WaitForExit()
Save-PlayLog $modeName
Write-Host "exit $($p.ExitCode)"
exit $p.ExitCode
