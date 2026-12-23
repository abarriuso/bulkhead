param([switch]$LlamaCpp, [switch]$Elegir)
$ErrorActionPreference = "Continue"
Set-Location $PSScriptRoot
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
try { $Host.UI.RawUI.WindowTitle = "bulkhead" } catch { }
$Moderna = [bool]$env:WT_SESSION
$ServidorForzado = if ($LlamaCpp) { "llamacpp" } else { "" }
$Profiles = @()
$utf8 = New-Object Text.UTF8Encoding $false
$envPath = Join-Path $PSScriptRoot ".env"
# Proyectos con carpeta compartida: "<nombre>.carpeta" guarda la ruta de Windows.
# Está fuera de cualquier carpeta compartida: un agente no puede cambiarla.
$DirProyectos = Join-Path $PSScriptRoot "proyectos"

# Debe coincidir con LABEL bulkhead.version del Dockerfile.
$VersionImagen = "9"
# Cada proyecto es el proyecto de Compose "bulkhead-<nombre>"; "general" es "bulkhead".
$Prefijo = "bulkhead"
$NombreValido = '^[a-z][a-z0-9-]{0,29}$'

# docker.exe deja la consola en modo "entrada VT" al salir y Read-Host empieza a
# recibir secuencias de escape (teclas, cambios de foco) como si fueran texto.
# Por eso docker no lee de la consola salvo cuando hace falta ($null | docker ...
# o -RedirectStandardInput) y antes de cada lectura se restaura el modo original.
$ModoEntrada = $null
try {
    Add-Type -Namespace Win32 -Name Consola -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint m);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint m);
'@
    $m = [uint32]0
    if ([Win32.Consola]::GetConsoleMode([Win32.Consola]::GetStdHandle(-10), [ref]$m)) { $ModoEntrada = $m }
} catch { }

function Leer($texto) {
    if ($null -ne $ModoEntrada) {
        try { [void][Win32.Consola]::SetConsoleMode([Win32.Consola]::GetStdHandle(-10), $ModoEntrada) } catch { }
    }
    try { $Host.UI.RawUI.FlushInputBuffer() } catch { }
    return Read-Host $texto
}

# docker sin tocar la consola: sin entrada y sin mensajes de error.
function Dock {
    $null | & docker @args 2> $null
}

function Ok($m)    { Write-Host "   OK  " -ForegroundColor Black -BackgroundColor Green -NoNewline; Write-Host "  $m" }
function Aviso($m) { Write-Host "   !!  " -ForegroundColor Black -BackgroundColor Yellow -NoNewline; Write-Host "  $m" -ForegroundColor Yellow }
function Fallo($m) { Write-Host "  ERROR" -ForegroundColor White -BackgroundColor Red -NoNewline; Write-Host "  $m" -ForegroundColor Red }
function Paso($m)  { Write-Host ""; Write-Host "   $m" -ForegroundColor White }
function Nota($m)  { Write-Host "         $m" -ForegroundColor DarkGray }
function Seccion($m) { Write-Host ""; Write-Host "   $m" -ForegroundColor DarkCyan }

function Banner {
    Clear-Host
    Write-Host ""
    Write-Host "  ┌──────────────────────────────────────────────────────────┐" -ForegroundColor DarkCyan
    Write-Host "  │" -ForegroundColor DarkCyan -NoNewline
    Write-Host "   bulkhead                                               " -ForegroundColor White -NoNewline
    Write-Host "│" -ForegroundColor DarkCyan
    Write-Host "  │" -ForegroundColor DarkCyan -NoNewline
    Write-Host "   Agentes de IA en un entorno aislado para cada uno de   " -ForegroundColor DarkGray -NoNewline
    Write-Host "│" -ForegroundColor DarkCyan
    Write-Host "  │" -ForegroundColor DarkCyan -NoNewline
    Write-Host "   tus proyectos, protegido por un cortafuegos.           " -ForegroundColor DarkGray -NoNewline
    Write-Host "│" -ForegroundColor DarkCyan
    Write-Host "  └──────────────────────────────────────────────────────────┘" -ForegroundColor DarkCyan
}

function Girar($i) {
    $f = if ($Moderna) { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" } else { "|", "/", "-", "\" }
    return $f[$i % $f.Count]
}

function Limpiar { Write-Host ("`r" + (" " * 78) + "`r") -NoNewline }

function LMStudioActivo {
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop "http://localhost:1234/v1/models" | Out-Null
        return $true
    } catch { return $false }
}

# Ejecuta docker con un indicador de progreso. Con -Silencioso no informa de los fallos.
function Esperar($texto, [string[]]$argumentos, [switch]$Silencioso) {
    $log = Join-Path $env:TEMP "bulkhead.log"
    $err = "$log.err"
    $vacio = "$log.in"
    Set-Content $vacio "" -NoNewline
    $p = Start-Process docker -ArgumentList $argumentos -NoNewWindow -PassThru `
        -RedirectStandardInput $vacio -RedirectStandardOutput $log -RedirectStandardError $err
    $null = $p.Handle
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    $i = 0
    while (-not $p.HasExited) {
        Write-Host ("`r   {0}    {1}  {2:mm\:ss}" -f (Girar $i), $texto, $reloj.Elapsed) -ForegroundColor Cyan -NoNewline
        Start-Sleep -Milliseconds 120
        $i++
    }
    $p.WaitForExit()
    Limpiar
    if ($p.ExitCode -ne 0) {
        if (-not $Silencioso) {
            Fallo $texto
            Nota "Últimas líneas del registro:"
            Get-Content $log, $err -ErrorAction SilentlyContinue | Select-Object -Last 25 | ForEach-Object { Nota "  $_" }
        }
        return $false
    }
    Ok ("{0}  ({1:mm\:ss})" -f $texto, $reloj.Elapsed)
    return $true
}

function Esperar-Tecla($titulo, $detalle) {
    Write-Host ""
    Aviso $titulo
    foreach ($linea in @($detalle)) { Nota $linea }
    Write-Host ""
    $r = Leer "   Pulsa Enter para continuar"
    if ($null -eq $r) { exit 0 }
}

function Opcion($n, $titulo, $desc) {
    Write-Host "     $n  " -ForegroundColor Cyan -NoNewline
    Write-Host $titulo.PadRight(24) -NoNewline
    Write-Host $desc -ForegroundColor DarkGray
}

# ─── Proyectos ────────────────────────────────────────────────────────────────

function NombreCompose($p) { if ($p -eq "general") { return $Prefijo } else { return "$Prefijo-$p" } }
function Contenedor($p) { return "$(NombreCompose $p)-workspace-1" }

function NombreDeProyecto($compose) {
    if ($compose -eq $Prefijo) { return "general" }
    if ($compose -like "$Prefijo-*") { return $compose.Substring($Prefijo.Length + 1) }
    return $null
}

# Lista de proyectos a partir de Docker: cada proyecto es un volumen de código
# "<proyecto>_workspace". Del contenedor (si existe) salen el estado y los puertos.
function Proyectos {
    $contenedores = @{}
    $ids = @(Dock ps -aq --filter "label=com.docker.compose.service=workspace")
    if ($ids.Count -gt 0) {
        $json = (Dock inspect @ids) -join "`n"
        if ($json) {
            # En PowerShell 5.1 ConvertFrom-Json entrega la lista entera como un solo objeto:
            # sin la variable intermedia, con dos o más proyectos el bucle daría una sola vuelta.
            $datos = $json | ConvertFrom-Json
            foreach ($c in @($datos)) {
                $p = NombreDeProyecto $c.Config.Labels.'com.docker.compose.project'
                if (-not $p) { continue }
                $desp = $null
                $b = $c.HostConfig.PortBindings.'3000/tcp'
                if ($b) { $desp = [int]$b[0].HostPort - 3000 }
                $contenedores[$p] = @{ Encendido = [bool]$c.State.Running; Desplazamiento = $desp }
            }
        }
    }
    $lista = @()
    foreach ($v in @(Dock volume ls -q --filter "label=com.docker.compose.volume=workspace")) {
        if ($v -notmatch "^$Prefijo(-(?<n>[a-z][a-z0-9-]*))?_workspace$") { continue }
        $n = if ($Matches.n) { $Matches.n } else { "general" }
        $c = $contenedores[$n]
        $lista += [pscustomobject]@{
            Nombre         = $n
            Encendido      = [bool]($c -and $c.Encendido)
            Desplazamiento = $(if ($c) { $c.Desplazamiento } else { $null })
        }
    }
    # Los de carpeta compartida no tienen volumen de código.
    foreach ($f in @(Get-ChildItem $DirProyectos -Filter "*.carpeta" -ErrorAction SilentlyContinue)) {
        $n = $f.BaseName
        if ($n -notmatch $NombreValido -or @($lista | Where-Object { $_.Nombre -eq $n }).Count -gt 0) { continue }
        $c = $contenedores[$n]
        $lista += [pscustomobject]@{
            Nombre         = $n
            Encendido      = [bool]($c -and $c.Encendido)
            Desplazamiento = $(if ($c) { $c.Desplazamiento } else { $null })
        }
    }
    return @($lista | Sort-Object Nombre)
}

# Puertos del proyecto: los que ya tenga su contenedor o, si no, el primer hueco libre.
# El proyecto n usa 3000+n, 5173+n y 8080+n; "general" usa los puertos originales.
function Desplazamiento($p) {
    $lista = @(Proyectos)
    $actual = @($lista | Where-Object { $_.Nombre -eq $p -and $null -ne $_.Desplazamiento })
    if ($actual.Count -gt 0) { return $actual[0].Desplazamiento }
    if ($p -eq "general") { return 0 }
    $usados = @($lista | Where-Object { $null -ne $_.Desplazamiento } | ForEach-Object { $_.Desplazamiento })
    $n = 1
    while ($usados -contains $n) { $n++ }
    return $n
}

function Puertos($n) { return @((3000 + $n), (5173 + $n), (8080 + $n)) }

# ─── Carpeta compartida ───────────────────────────────────────────────────────
# Opcional, por proyecto. El agente ve solo esa carpeta, nunca el resto del disco. Se
# rechazan las que darían al agente algo más que el proyecto: raíces de unidad, la
# carpeta personal entera, carpetas del sistema, la de bulkhead (podría cambiar el
# lanzador) o la de otro proyecto. Se comprueba al crearla y en cada arranque.

# "<nombre>.carpeta": la ruta en la primera línea y el modo en la segunda: "lectura"
# (en /entrada, solo lectura; el trabajo queda en Docker) o "escritura" (es /workspace).
function LineasCarpeta($p) {
    $f = Join-Path $DirProyectos "$p.carpeta"
    if (-not (Test-Path -LiteralPath $f)) { return @() }
    return @(([IO.File]::ReadAllText($f, $utf8)) -split "`r?`n" | ForEach-Object { $_.Trim() })
}
function CarpetaDe($p) { $l = LineasCarpeta $p; if ($l.Count -ge 1 -and $l[0]) { return $l[0] }; return $null }
function ModoCarpeta($p) { $l = LineasCarpeta $p; if ($l.Count -ge 2 -and $l[1] -eq "lectura") { return "lectura" }; return "escritura" }

function Normal($r) {
    try { return [IO.Path]::GetFullPath($r).TrimEnd('\') } catch { return $null }
}

# ¿$a es $b o está dentro de $b?
function Dentro($a, $b) {
    if (-not $a -or -not $b) { return $false }
    return ($a -eq $b) -or $a.StartsWith("$b\", [StringComparison]::OrdinalIgnoreCase)
}

function CarpetaPeligrosa($ruta, $proyecto) {
    $r = Normal $ruta
    if (-not $r) { return "no es una ruta válida" }
    if ($r -notmatch '^[A-Za-z]:\\.') { return "tiene que ser una carpeta de un disco de este PC, no la raíz de una unidad ni una carpeta de red" }
    $repo = Normal $PSScriptRoot
    if ((Dentro $r $repo) -or (Dentro $repo $r)) { return "es o contiene la carpeta de bulkhead: el agente podría cambiar el propio lanzador" }
    $perfil = Normal $env:USERPROFILE
    if (Dentro $perfil $r) { return "contiene tu carpeta personal entera" }
    # .ssh, .aws, .gnupg...: las carpetas personales que empiezan por punto guardan claves.
    if ($r.StartsWith("$perfil\.", [StringComparison]::OrdinalIgnoreCase)) { return "es una carpeta de configuración, donde los programas guardan claves" }
    if ((Dentro $r (Split-Path $perfil -Parent)) -and -not (Dentro $r $perfil)) { return "es la carpeta personal de otro usuario" }
    $sistema = @($env:windir, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:APPDATA, $env:LOCALAPPDATA,
        (Join-Path $perfil ".ssh"), (Join-Path $perfil ".docker"), (Join-Path $perfil ".config"), (Join-Path $perfil ".claude"),
        [Environment]::GetFolderPath("Startup")) | Where-Object { $_ } | ForEach-Object { Normal $_ }
    foreach ($s in $sistema) {
        if ((Dentro $r $s) -or (Dentro $s $r)) { return "es o contiene una carpeta del sistema, de programas o de configuración ($s)" }
    }
    $personales = @([Environment]::GetFolderPath("Desktop"), [Environment]::GetFolderPath("MyDocuments"),
        [Environment]::GetFolderPath("MyPictures"), [Environment]::GetFolderPath("MyMusic"), [Environment]::GetFolderPath("MyVideos"),
        (Join-Path $perfil "Downloads"), $env:OneDrive, $env:OneDriveCommercial) | Where-Object { $_ } | ForEach-Object { Normal $_ }
    foreach ($s in $personales) {
        if (Dentro $s $r) { return "contiene tu carpeta '$(Split-Path $s -Leaf)' entera: crea una subcarpeta solo para este proyecto" }
    }
    foreach ($f in @(Get-ChildItem $DirProyectos -Filter "*.carpeta" -ErrorAction SilentlyContinue)) {
        if ($f.BaseName -eq $proyecto) { continue }
        $o = Normal (CarpetaDe $f.BaseName)
        if ((Dentro $r $o) -or (Dentro $o $r)) { return "ya la usa el proyecto $($f.BaseName): cada proyecto necesita su propia carpeta" }
    }
    # Un enlace (junction o simbólico) podría apuntar a cualquier otra carpeta.
    $actual = $r
    while ($actual -and $actual -match '^[A-Za-z]:\\.') {
        if (Test-Path -LiteralPath $actual) {
            $it = Get-Item -LiteralPath $actual -Force -ErrorAction SilentlyContinue
            if ($it -and ($it.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return "es o está dentro de un enlace a otra carpeta ($actual)" }
        }
        $actual = Split-Path $actual -Parent
    }
    return $null
}

# Lo que el agente deja en la carpeta llega a Windows. Estos archivos se ejecutan solos
# si se usa git o VS Code de Windows sobre ella, fuera del entorno aislado.
function RiesgosCarpeta($carpeta) {
    $r = @()
    $hooks = Join-Path $carpeta ".git\hooks"
    $activos = @(Get-ChildItem -LiteralPath $hooks -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ne ".sample" })
    if ($activos.Count -gt 0) { $r += "ganchos de git: $(($activos | ForEach-Object Name) -join ', ') (se ejecutan con el git de Windows)" }
    if (Test-Path -LiteralPath (Join-Path $carpeta ".vscode\tasks.json")) { $r += ".vscode\tasks.json (tareas que el VS Code de Windows puede ejecutar)" }
    $ejecutables = @(Get-ChildItem -LiteralPath $carpeta -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in ".bat", ".cmd", ".ps1", ".exe", ".lnk", ".vbs", ".js", ".scr", ".msi" })
    if ($ejecutables.Count -gt 0) { $r += "ejecutables en la raíz: $(($ejecutables | Select-Object -First 5 | ForEach-Object Name) -join ', ')" }
    return $r
}

# Pregunta la carpeta y la deja guardada. Devuelve $false si se cancela.
function ElegirCarpeta($nombre, $modo) {
    $sugerida = Join-Path $env:USERPROFILE "bulkhead\$nombre"
    Write-Host ""
    if ($modo -eq "lectura") {
        Ok "Solo lectura: el agente no puede cambiar ni borrar nada de esa carpeta"
        Nota "Dentro del proyecto la verá en /entrada. Lo que haga lo guarda en el proyecto,"
        Nota "dentro de Docker; tus archivos de Windows quedan intactos."
        Nota "Ojo: lo que lea sí lo puede enviar a Anthropic al trabajar con Claude. No"
        Nota "compartas una carpeta con datos que no deban salir de tu PC."
    } else {
        Aviso "Una carpeta compartida aísla menos que guardarlo todo dentro de Docker"
        Nota "El agente puede leer, cambiar y borrar todo lo que haya en ella, y lo que deje"
        Nota "llega a tu Windows. Para que siga siendo seguro:"
        Nota "  - Usa una carpeta nueva y vacía, solo para este proyecto."
        Nota "  - No ejecutes en Windows lo que cree el agente sin revisarlo (.bat, .ps1, .exe...)."
        Nota "  - No uses el git ni el VS Code de Windows sobre ella: trabaja con la terminal"
        Nota "    y el VS Code del proyecto (opciones 4 y 5). Los ganchos de git y las tareas"
        Nota "    de VS Code se ejecutarían en tu PC sin ninguna protección."
    }
    Write-Host ""
    $c = Leer "   Carpeta (Enter = $sugerida)"
    if ($null -eq $c) { exit 0 }
    $c = $c.Trim().Trim('"')
    if (-not $c) { $c = $sugerida }
    $c = Normal $c
    $motivo = CarpetaPeligrosa $c $nombre
    if ($motivo) { Esperar-Tecla "No se puede compartir esa carpeta" "Motivo: $motivo"; return $false }
    if (Test-Path -LiteralPath $c) {
        if (-not (Test-Path -LiteralPath $c -PathType Container)) { Esperar-Tecla "Eso es un archivo, no una carpeta" $c; return $false }
        $n = @(Get-ChildItem -LiteralPath $c -Force -ErrorAction SilentlyContinue).Count
        if ($n -gt 0 -and $modo -ne "lectura") {
            Write-Host ""
            Aviso "La carpeta ya tiene $n elemento(s): el agente podrá leerlos, cambiarlos y borrarlos"
            $r = Leer "   ¿Compartirla igualmente? (s/N)"
            if ($null -eq $r) { exit 0 }
            if ($r.Trim() -notmatch '^[sS]') { return $false }
        }
    } else {
        New-Item -ItemType Directory -Force -Path $c | Out-Null
    }
    Write-Host ""
    if (@(Get-ChildItem -LiteralPath $c -Force -ErrorAction SilentlyContinue).Count -gt 0 -and -not (RevisarSecretos $c)) { return $false }
    New-Item -ItemType Directory -Force $DirProyectos | Out-Null
    [IO.File]::WriteAllText((Join-Path $DirProyectos "$nombre.carpeta"), "$c`n$modo`n", $utf8)
    Ok "Carpeta compartida ($(if ($modo -eq 'lectura') { 'solo lectura' } else { 'lectura y escritura' })): $c"
    return $true
}

function Encender($p) {
    $env:FIREWALL_RED = RedDe $p
    # Carpeta de Windows compartida o, si no, el volumen de Docker del proyecto.
    $carpeta = CarpetaDe $p
    if ($carpeta) {
        $motivo = CarpetaPeligrosa $carpeta $p
        if ($motivo) {
            Fallo "No se comparte la carpeta $carpeta"
            Nota "Motivo: $motivo"
            return $false
        }
        if (-not (Test-Path -LiteralPath $carpeta -PathType Container)) {
            Fallo "No existe la carpeta compartida del proyecto: $carpeta"
            Nota "Si la has movido, vuelve a crearla en su sitio o borra el proyecto."
            return $false
        }
        if ((ModoCarpeta $p) -eq "lectura") {
            $env:CARPETA = "workspace"
            $env:ENTRADA = ($carpeta -replace '\\', '/')
        } else {
            $env:CARPETA = ($carpeta -replace '\\', '/')
            $env:ENTRADA = "entrada"
        }
    } else {
        $env:CARPETA = "workspace"
        $env:ENTRADA = "entrada"
    }
    $pu = Puertos (Desplazamiento $p)
    $env:PROYECTO = $p
    $env:PUERTO_3000 = "$($pu[0])"
    $env:PUERTO_5173 = "$($pu[1])"
    $env:PUERTO_8080 = "$($pu[2])"
    $ok = Esperar "Encendiendo el proyecto $p" @("compose", "-p", (NombreCompose $p), "up", "-d", "--wait", "workspace")
    if (-not $ok) {
        Write-Host ""
        Nota "Causas habituales: un puerto ocupado ($($pu -join ', ')) o un problema del cortafuegos."
        Nota "Registro completo: docker logs $(Contenedor $p)"
    }
    return $ok
}

# ─── Copias de seguridad ──────────────────────────────────────────────────────
# Dentro del contenedor, como root, en un volumen al que el agente no llega (scripts/copias).

function Copias($p, [string[]]$argumentos) {
    return @(Dock exec -u root (Contenedor $p) copias @argumentos)
}

# Antes de cada sesión: si no hay cambios desde la última copia, no hace nada.
function CopiaAntes($p) {
    $ok = Esperar "Copia de seguridad del proyecto" @("exec", "-u", "root", (Contenedor $p), "copias", "crear") -Silencioso
    if (-not $ok) {
        Aviso "No se pudo hacer la copia de seguridad antes de abrir la sesión"
        $r = Leer "   ¿Abrir igualmente? (s/N)"
        if ($null -eq $r) { exit 0 }
        return ($r.Trim() -match '^[sS]')
    }
    return $true
}

function MenuCopias($p) {
    while ($true) {
        Banner
        Paso "COPIAS DE SEGURIDAD DEL PROYECTO $p"
        Nota "Se hace una antes de cada sesión, si hubo cambios. Se guardan las 15 últimas,"
        Nota "fuera del alcance del agente: aunque lo borre todo, puedes volver atrás."
        Nota "No incluyen node_modules ni .venv (se reinstalan con npm install o pip)."
        $lista = @(Copias $p @("listar") | Where-Object { $_ -match '\|' })
        Write-Host ""
        if ($lista.Count -eq 0) { Nota "Todavía no hay ninguna copia." }
        for ($i = 0; $i -lt $lista.Count; $i++) {
            $nombre, $tam = $lista[$i] -split '\|'
            $fecha = $nombre
            # El nombre lleva la hora UTC.
            if ($nombre -match '^(\d{4}-\d{2}-\d{2}_\d{6})_(.*)$') {
                $motivo = $Matches[2]
                $utc = [datetime]::ParseExact($Matches[1], "yyyy-MM-dd_HHmmss", [Globalization.CultureInfo]::InvariantCulture)
                $fecha = "{0}   ({1})" -f [datetime]::SpecifyKind($utc, "Utc").ToLocalTime().ToString("dd'/'MM'/'yyyy  HH':'mm"), $motivo
            }
            Write-Host "     $($i + 1)  " -ForegroundColor Cyan -NoNewline
            Write-Host $fecha.PadRight(44) -NoNewline
            Write-Host $tam -ForegroundColor DarkGray
        }
        Write-Host ""
        Opcion "C" "Copiar ahora"   "Guarda el estado actual del proyecto"
        Opcion "0" "Volver"         ""
        Write-Host ""
        $op = Leer "   Número de una copia para restaurarla, o una opción"
        if ($null -eq $op) { exit 0 }
        $op = $op.Trim().ToUpper()
        $num = 0
        if ($op -eq "0" -or $op -eq "") { return }
        if ($op -eq "C") {
            Write-Host ""
            Copias $p @("crear", "manual") | ForEach-Object { Nota $_ }
            Start-Sleep -Seconds 2
        } elseif ([int]::TryParse($op, [ref]$num) -and $num -ge 1 -and $num -le $lista.Count) {
            $nombre = ($lista[$num - 1] -split '\|')[0]
            Write-Host ""
            Aviso "El proyecto volverá a como estaba en esa copia"
            Nota "Antes se guarda una copia del estado actual, así que también se puede deshacer."
            Nota "Cierra Claude Code y las demás herramientas abiertas de este proyecto antes."
            $r = Leer "   ¿Restaurar? (s/N)"
            if ($null -eq $r) { exit 0 }
            if ($r.Trim() -match '^[sS]') {
                Copias $p @("restaurar", $nombre) | ForEach-Object { Nota $_ }
                Leer "   Pulsa Enter para continuar" | Out-Null
            }
        } else {
            Esperar-Tecla "Opción no válida: '$op'" "Escribe el número de una copia, C o 0."
        }
    }
}

# ─── Red de cada proyecto ─────────────────────────────────────────────────────
# "<nombre>.red" guarda la elección propia del proyecto; sin ese archivo usa la general
# (.env). "cerrada" es sin internet: solo tiene sentido con un modelo local.

$NombreRed = @{
    estricta = "estricta: solo Anthropic"
    normal   = "normal: Anthropic, GitHub, npm y PyPI"
    cerrada  = "sin conexión: no sale nada, ni siquiera a Anthropic"
}

function RedDe($p) {
    $f = Join-Path $DirProyectos "$p.red"
    if (Test-Path -LiteralPath $f) {
        $r = ([IO.File]::ReadAllText($f, $utf8)).Trim()
        if ($NombreRed.ContainsKey($r)) { return $r }
        return "estricta"
    }
    return $script:Red
}

function FijarRed($p, $red) {
    New-Item -ItemType Directory -Force $DirProyectos | Out-Null
    [IO.File]::WriteAllText((Join-Path $DirProyectos "$p.red"), "$red`n", $utf8)
}

function MenuRed($p) {
    Banner
    Paso "INTERNET DEL PROYECTO $p"
    Nota "Ahora: $($NombreRed[(RedDe $p)])"
    Nota "El cambio es solo para este proyecto."
    Write-Host ""
    Opcion 1 "Estricta"     "Solo Anthropic. Sin GitHub, npm ni PyPI"
    Opcion 2 "Normal"       "También GitHub, npm y PyPI, para instalar dependencias y subir código"
    if (Usa "local") { Opcion 3 "Sin conexión" "No sale nada. Solo funciona tu modelo local, no Claude" }
    Opcion 0 "Volver"       ""
    Write-Host ""
    $op = Leer "   Elige una opción y pulsa Enter"
    if ($null -eq $op) { exit 0 }
    $nueva = switch ($op.Trim()) { "1" { "estricta" } "2" { "normal" } "3" { if (Usa "local") { "cerrada" } } }
    if (-not $nueva -or $nueva -eq (RedDe $p)) { return $true }
    Write-Host ""
    Aviso "Se reinicia el proyecto: guarda y cierra antes lo que tengas abierto en él"
    Nota "Los archivos y las conversaciones se conservan (para seguir: ia claude -c)."
    $r = Leer "   ¿Cambiar? (S/n)"
    if ($null -eq $r) { exit 0 }
    if ($r.Trim() -match '^[nN]') { return $true }
    FijarRed $p $nueva
    Write-Host ""
    return (Encender $p)
}

# Proyectos encendidos con una red o un acceso al PC distintos de los elegidos ahora.
function SinAplicar {
    $vscode = if (Usa "vscode") { "1" } else { "0" }
    foreach ($pr in @(Proyectos | Where-Object { $_.Encendido })) {
        $e = @(Dock inspect --format '{{range .Config.Env}}{{println .}}{{end}}' (Contenedor $pr.Nombre))
        if ($e.Count -eq 0) { continue }
        if ($e -notcontains "FIREWALL_RED=$(RedDe $pr.Nombre)" -or $e -notcontains "LOCAL_URL=$UrlLocal" -or $e -notcontains "FIREWALL_VSCODE=$vscode") { $pr.Nombre }
    }
}

# Un cambio de red no vale para un proyecto encendido hasta que se reinicia: se avisa.
function AplicarAhora {
    $lista = @(SinAplicar)
    if ($lista.Count -eq 0) { return }
    Write-Host ""
    Aviso "Siguen con la configuración anterior: $($lista -join ', ')"
    Nota "Para aplicar el cambio hay que reiniciarlos. Se cierra lo que tengas abierto en"
    Nota "ellos; los archivos y las conversaciones se conservan."
    $r = Leer "   ¿Reiniciarlos ahora? (S/n)"
    if ($null -eq $r) { exit 0 }
    if ($r.Trim() -match '^[nN]') { Nota "Se aplicará cuando vuelvas a abrir cada proyecto."; Start-Sleep -Seconds 2; return }
    foreach ($p in $lista) { if (-not (Encender $p)) { Esperar-Tecla "No se pudo reiniciar $p" "Revisa los mensajes de arriba." } }
}

# ─── Secretos ─────────────────────────────────────────────────────────────────

# Antes de que un agente vea una carpeta o un archivo: busca claves y contraseñas en un
# contenedor aparte, sin red y en solo lectura (scripts/secretos). $false = no seguir.
function RevisarSecretos($ruta) {
    $destino = if (Test-Path -LiteralPath $ruta -PathType Container) { "/x" } else { "/x/" + (Split-Path $ruta -Leaf) }
    Write-Host "         Buscando claves y contraseñas..." -ForegroundColor DarkGray -NoNewline
    $salida = @(Dock run --rm --network none --read-only --cap-drop ALL --security-opt no-new-privileges -u node -v "${ruta}:${destino}:ro" --entrypoint secretos (Imagen) /x)
    $codigo = $LASTEXITCODE
    Limpiar
    $avisos = @($salida | Where-Object { $_ -match '\|' })
    if ($codigo -eq 0 -and $avisos.Count -eq 0) {
        Ok "No se han encontrado claves ni contraseñas conocidas"
        Nota "Es una ayuda, no una garantía: no reconoce datos personales. Échale un vistazo tú."
        return $true
    }
    if ($avisos.Count -gt 0) {
        Aviso "Hay $($avisos.Count) archivo(s) que parecen secretos, y el agente podría leerlos:"
        foreach ($a in ($avisos | Select-Object -First 10)) { $m, $f = $a -split '\|', 2; Nota "- $f  ($m)" }
        if ($avisos.Count -gt 10) { Nota "- ... y $($avisos.Count - 10) más" }
        Nota "Lo mejor es sacarlos de ahí antes de seguir."
    }
    if ($codigo -eq 3) { Aviso "No se ha revisado todo: la carpeta es muy grande o tiene archivos que no se pueden leer" }
    elseif ($codigo -ne 0) { Aviso "No se ha podido revisar si hay claves o contraseñas" }
    $r = Leer "   ¿Seguir igualmente? (s/N)"
    if ($null -eq $r) { exit 0 }
    return ($r.Trim() -match '^[sS]')
}

# ─── Meter y sacar archivos ───────────────────────────────────────────────────

function MenuArchivos($p) {
    while ($true) {
        Banner
        Paso "ARCHIVOS DEL PROYECTO $p"
        Nota "Copia archivos entre tu PC y el proyecto sin compartir ninguna carpeta."
        Write-Host ""
        Opcion 1 "Meter en el proyecto" "Copia un archivo o una carpeta de tu PC. El original no se toca"
        Opcion 2 "Sacar del proyecto"   "Guarda todo en un ZIP en tu carpeta Descargas"
        Opcion 0 "Volver"               ""
        Write-Host ""
        $op = Leer "   Elige una opción y pulsa Enter"
        if ($null -eq $op) { exit 0 }
        switch ($op.Trim()) {
            "1" { MeterArchivos $p }
            "2" { SacarArchivos $p }
            { $_ -in "", "0" } { return }
            default { Esperar-Tecla "Opción no válida: '$op'" "Escribe 1, 2 o 0." }
        }
    }
}

function MeterArchivos($p) {
    Write-Host ""
    Nota "Escribe la ruta o arrastra el archivo o la carpeta a esta ventana."
    $ruta = Leer "   Archivo o carpeta (Enter para cancelar)"
    if ($null -eq $ruta) { exit 0 }
    $ruta = $ruta.Trim().Trim('"')
    if (-not $ruta) { return }
    $ruta = Normal $ruta
    if (-not $ruta -or -not (Test-Path -LiteralPath $ruta)) { Esperar-Tecla "No existe" "$ruta"; return }
    if (Test-Path -LiteralPath $ruta -PathType Container) {
        $motivo = CarpetaPeligrosa $ruta $p
        if ($motivo) { Esperar-Tecla "No se puede copiar esa carpeta" "Motivo: $motivo"; return }
    }
    Write-Host ""
    if (-not (RevisarSecretos $ruta)) { return }
    $c = Contenedor $p
    $nombre = Split-Path $ruta -Leaf
    $tmp = "/tmp/meter-" + [guid]::NewGuid().ToString("N")
    Dock exec -u node $c test -e "/workspace/$nombre" | Out-Null
    if ($LASTEXITCODE -eq 0) { Esperar-Tecla "El proyecto ya tiene '$nombre'" "Cámbiale el nombre y vuelve a intentarlo: así no se pierde lo que hay."; return }
    Dock cp $ruta "${c}:$tmp" | Out-Null
    $bien = $LASTEXITCODE -eq 0
    if ($bien) {
        # Lo copiado es de root: el agente necesita su propia copia para poder cambiarla.
        Dock exec -u node $c cp -r $tmp "/workspace/$nombre" | Out-Null
        $bien = $LASTEXITCODE -eq 0
    }
    Dock exec -u root $c rm -rf $tmp | Out-Null
    if ($bien) { Ok "Copiado en el proyecto: $nombre"; Start-Sleep -Seconds 2 }
    else { Esperar-Tecla "No se pudo copiar" "Comprueba que el archivo no esté abierto en otro programa y que haya espacio en el disco." }
}

function SacarArchivos($p) {
    $c = Contenedor $p
    Write-Host ""
    Nota "Preparando el ZIP (sin .git, node_modules ni .venv)..."
    $salida = @(Dock exec -u root $c actividad zip)
    if ($LASTEXITCODE -ne 0) { Esperar-Tecla "No se pudo crear el ZIP" $salida; return }
    $descargas = Join-Path $env:USERPROFILE "Downloads"
    if (-not (Test-Path $descargas)) { $descargas = $env:USERPROFILE }
    $zip = Join-Path $descargas ("bulkhead-{0}-{1}.zip" -f $p, (Get-Date -Format "yyyyMMdd-HHmmss"))
    Dock cp "${c}:/copias/.exportar.zip" $zip | Out-Null
    $bien = $LASTEXITCODE -eq 0
    Dock exec -u root $c rm -f /copias/.exportar.zip | Out-Null
    if (-not $bien) { Esperar-Tecla "No se pudo guardar el ZIP" $zip; return }
    # Como si viniera de internet: Windows avisa antes de ejecutar algo que salga de él.
    try { Set-Content -LiteralPath $zip -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3" -ErrorAction Stop } catch { }
    Ok "Guardado: $zip"
    foreach ($l in $salida) { Nota $l }
    Start-Process explorer.exe "/select,`"$zip`""
    Write-Host ""
    Leer "   Pulsa Enter para continuar" | Out-Null
}

function VerActividad($p) {
    Banner
    Paso "ACTIVIDAD DEL PROYECTO $p"
    Nota "Qué archivos han cambiado y a dónde se ha intentado conectar."
    Write-Host ""
    # Hora local en formato POSIX (signo al revés): la imagen no tiene zonas horarias.
    $d = [TimeZoneInfo]::Local.GetUtcOffset([datetime]::Now)
    $tz = "LOC{0}{1:00}:{2:00}" -f $(if ($d.Ticks -lt 0) { "+" } else { "-" }), [Math]::Abs($d.Hours), [Math]::Abs($d.Minutes)
    Dock exec -u root -e "TZ=$tz" (Contenedor $p) actividad | ForEach-Object { Write-Host "     $_" }
    Write-Host ""
    Nota "¿Algo que no esperabas? Con la opción 9 vuelves a una copia anterior."
    Write-Host ""
    Leer "   Pulsa Enter para volver al menú" | Out-Null
}

# Versión publicada más nueva que esta, o $null. Solo consulta un número en GitHub, sin
# enviar nada. AVISAR_VERSION=no en .env lo desactiva.
function VersionNueva {
    if ((LeerEnv "AVISAR_VERSION") -eq "no") { return $null }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $t = (Invoke-RestMethod -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop "https://api.github.com/repos/abarriuso/bulkhead/releases/latest").tag_name
        if ($t -match '^v(\d+)$' -and [int]$Matches[1] -gt [int]$VersionImagen) { return $Matches[1] }
    } catch { }
    return $null
}

function Abrir($p, $titulo, [string[]]$comando) {
    if (-not (CopiaAntes $p)) { return }
    $exec = @("exec", "-it", "-u", "node", "-w", "/workspace", (Contenedor $p)) + $comando
    if (Get-Command wt.exe -ErrorAction SilentlyContinue) {
        & wt.exe -w 0 new-tab --title "$titulo ($p)" -d $PSScriptRoot docker @exec
        Ok "$titulo abierto en una pestaña nueva de esta ventana"
    } else {
        Start-Process docker -ArgumentList $exec -WorkingDirectory $PSScriptRoot
        Ok "$titulo abierto en una ventana nueva"
        Nota "Con Windows Terminal se abriría como pestaña: https://aka.ms/terminal"
    }
    Start-Sleep -Seconds 2
}

# Comando interactivo en esta misma ventana (iniciar sesión, clonar...).
function Aqui($p, [string[]]$comando) {
    & docker exec -it -u node -w /workspace (Contenedor $p) @comando
    return ($LASTEXITCODE -eq 0)
}

function AbrirVSCode($p) {
    if (-not (Get-Command code -ErrorAction SilentlyContinue)) {
        Esperar-Tecla "VS Code no está instalado" @(
            "Instálalo desde https://code.visualstudio.com (deja marcada la opción 'Agregar a PATH')",
            "y vuelve a elegir esta opción.")
        return
    }
    if (-not (CopiaAntes $p)) { return }
    $c = Contenedor $p
    # VS Code se conecta al contenedor ya encendido. Esta configuración hace que
    # entre como el usuario node y abra /workspace.
    $config = '{ "workspaceFolder": "/workspace", "remoteUser": "node" }'
    $base = Join-Path $env:APPDATA "Code\User\globalStorage\ms-vscode-remote.remote-containers"
    $imagen = Dock inspect --format "{{.Config.Image}}" $c
    foreach ($par in @(@("imageConfigs", $imagen), @("nameConfigs", $c))) {
        if (-not $par[1]) { continue }
        $dir = Join-Path $base $par[0]
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir ([uri]::EscapeDataString($par[1]).ToLower() + ".json")), $config, $utf8)
    }
    Paso "Abriendo VS Code..."
    Nota "La primera vez instala la extensión Dev Containers y tarda un poco más."
    & code --install-extension ms-vscode-remote.remote-containers *> $null
    $hex = -join ([Text.Encoding]::UTF8.GetBytes($c) | ForEach-Object { $_.ToString("x2") })
    & code --folder-uri "vscode-remote://attached-container+$hex/workspace"
    Ok "VS Code abierto en el proyecto $p"
    Start-Sleep -Seconds 2
}

function MenuProyecto($p) {
    if (-not (Encender $p)) { Esperar-Tecla "No se pudo encender el proyecto $p" "Revisa los mensajes de arriba."; return }
    $pu = Puertos (Desplazamiento $p)
    $c = Contenedor $p
    while ($true) {
        Banner
        Write-Host ""
        Write-Host "   Comprobando el estado..." -ForegroundColor DarkGray -NoNewline
        $estado = (Dock exec -u node $c ia --estado) -split "\|"
        Limpiar
        $modelo = if ($estado.Count -ge 1 -and $estado[0]) { $estado[0] } else { "desconocido" }
        $api    = if ($estado.Count -ge 2 -and $estado[1]) { $estado[1] } else { "desconocido" }
        $gh     = if ($estado.Count -ge 3 -and $estado[2]) { $estado[2] } else { "" }
        $hayModelo = $modelo -notin @("sin servidor", "sin modelo cargado", "desconocido", "desactivado")
        $hayApi = $api -eq "configurada"
        $redP = RedDe $p
        $claude = (Usa "claude") -and $redP -ne "cerrada"
        $local = Usa "local"
        $carpeta = CarpetaDe $p

        Write-Host "   PROYECTO  " -ForegroundColor DarkCyan -NoNewline
        Write-Host $p -ForegroundColor White
        Write-Host ""
        Write-Host "   Archivos        " -ForegroundColor DarkGray -NoNewline
        $lectura = $carpeta -and (ModoCarpeta $p) -eq "lectura"
        if ($lectura) {
            Write-Host "dentro de Docker" -ForegroundColor Green -NoNewline
            Write-Host "  ·  lee $carpeta en /entrada (solo lectura)" -ForegroundColor DarkGray
        } elseif ($carpeta) { Write-Host "$carpeta  (carpeta compartida con Windows)" -ForegroundColor Yellow }
        else { Write-Host "dentro de Docker, aislados de tu PC" -ForegroundColor Green }
        Write-Host "   Navegador       " -ForegroundColor DarkGray -NoNewline
        Write-Host ("http://localhost:{0}   :{1}   :{2}" -f $pu[0], $pu[1], $pu[2])
        Nota "        (dentro del proyecto son los puertos 3000, 5173 y 8080)"
        Write-Host "   Internet        " -ForegroundColor DarkGray -NoNewline
        Write-Host "$($NombreRed[$redP]) (opción I)" -ForegroundColor $(if ($redP -eq "normal") { "Yellow" } else { "Green" })
        if ($redP -eq "normal") {
            Write-Host "   GitHub          " -ForegroundColor DarkGray -NoNewline
            if ($gh) { Write-Host "conectado como $gh" -ForegroundColor Green } else { Write-Host "sin conectar (opción 6)" -ForegroundColor DarkGray }
        }
        Write-Host "   Copias          " -ForegroundColor DarkGray -NoNewline
        Write-Host "automáticas antes de cada sesión, fuera del alcance del agente (opción 9)" -ForegroundColor Green
        if ($local) {
            Write-Host "   Modelo local    " -ForegroundColor DarkGray -NoNewline
            Write-Host $modelo -ForegroundColor $(if ($hayModelo) { "Green" } else { "DarkGray" })
        }
        if ($claude) {
            Write-Host "   API Anthropic   " -ForegroundColor DarkGray -NoNewline
            Write-Host $api -ForegroundColor $(if ($hayApi) { "Green" } else { "DarkGray" })
        }
        if ($carpeta -and -not $lectura) {
            foreach ($riesgo in @(RiesgosCarpeta $carpeta)) { Aviso "En la carpeta compartida hay $riesgo" }
        }

        Seccion "TRABAJAR CON IA"
        if ($claude) {
            Opcion 1 "Claude Code"          "Con tu cuenta de Claude (Pro, Max o Team)"
            Opcion 2 "Claude Code autónomo" "No pide permiso. Solo con proyectos y repositorios de confianza"
        }
        if ($local) { Opcion 3 "OpenCode local" "Con tu modelo local. Gratis; el modelo corre en tu PC" }
        Seccion "HERRAMIENTAS"
        Opcion 4 "Terminal"             "Línea de comandos del proyecto: git, gh, npm, python..."
        if (Usa "vscode") { Opcion 5 "VS Code" "Abre el proyecto en el editor" }
        if ($redP -eq "normal") { Opcion 6 "Conectar GitHub" "Para descargar repositorios privados y subir cambios" }
        Opcion "F" "Archivos"           "Mete archivos de tu PC en el proyecto, o sácalos"
        Seccion "CONTROL"
        Opcion 9 "Copias de seguridad"  "Vuelve a como estaba el proyecto antes de una sesión"
        Opcion "V" "Ver actividad"      "Archivos cambiados y conexiones, también las bloqueadas"
        Opcion "I" "Internet"           "A dónde puede conectarse este proyecto"
        if ($claude -or $local) {
            Seccion "AVANZADO"
            if ($claude) { Opcion 7 "Claude Code con API" "Pago por uso. Necesita ANTHROPIC_API_KEY en .env" }
            if ($local) { Opcion 8 "Modelos locales" "Lista los modelos del servidor local" }
        }
        Write-Host ""
        Opcion 0 "Volver a proyectos"   "El proyecto sigue encendido"
        Write-Host ""
        Nota "Cada herramienta se abre en una pestaña nueva y este menú sigue aquí."
        Write-Host ""
        $op = Leer "   Elige una opción y pulsa Enter"
        if ($null -eq $op) { exit 0 }

        $op = $op.Trim()
        # Las opciones de lo que no se usa no están en el menú.
        if (($op -in "1", "2", "7" -and -not $claude) -or ($op -in "3", "8" -and -not $local) -or ($op -eq "5" -and -not (Usa "vscode")) -or ($op -eq "6" -and $redP -ne "normal")) {
            $op = "?$op"
        }
        switch ($op) {
            ""  { }
            "1" { Abrir $p "Claude Code" @("ia", "claude") }
            "2" { Abrir $p "Claude Code autónomo" @("ia", "auto") }
            "3" {
                if ($hayModelo) { Abrir $p "OpenCode local" @("ia", "local") }
                elseif ($LlamaCpp) { Esperar-Tecla "El modelo local aún no está listo" "llama.cpp puede estar descargando el modelo. Míralo con: docker compose logs -f llamacpp" }
                else { Esperar-Tecla "No hay modelo local" "Abre LM Studio, carga un modelo y pulsa Developer -> Start Server." }
            }
            "4" { Abrir $p "Terminal" @("bash") }
            "5" { AbrirVSCode $p }
            "6" {
                Write-Host ""
                [void](Aqui $p @("ia", "github"))
                Leer "   Pulsa Enter para volver al menú" | Out-Null
            }
            "7" {
                if ($hayApi) { Abrir $p "Claude Code (API)" @("ia", "claude-api") }
                else { Esperar-Tecla "Falta la clave de API" "Añade ANTHROPIC_API_KEY=tu-clave en el archivo .env de esta carpeta y vuelve a ejecutar iniciar.cmd." }
            }
            "8" {
                Paso "Modelos disponibles"
                Dock exec -u node $c ia modelos | ForEach-Object { Nota $_ }
                Write-Host ""
                Leer "   Pulsa Enter para volver al menú" | Out-Null
            }
            "9" { MenuCopias $p }
            "F" { MenuArchivos $p }
            "V" { VerActividad $p }
            "I" { if (-not (MenuRed $p)) { Esperar-Tecla "No se pudo reiniciar el proyecto $p" "Revisa los mensajes de arriba."; return } }
            "0" { return }
            default { Esperar-Tecla "Opción no válida: '$($op.TrimStart('?'))'" "Escribe un número o una letra del menú y pulsa Enter." }
        }
    }
}

function NuevoProyecto {
    Banner
    Paso "NUEVO PROYECTO"
    Nota "Cada proyecto tiene su propio contenedor: sus archivos, sus puertos, sus"
    Nota "sesiones y su historial de git. Los agentes de un proyecto no ven los de otro."
    Write-Host ""
    Nota "Nombre corto en minúsculas, sin espacios ni tildes. Ejemplos: web, tienda, mi-app"
    $nombre = Leer "   Nombre (Enter para cancelar)"
    if ($null -eq $nombre) { exit 0 }
    $nombre = $nombre.Trim().ToLower()
    if (-not $nombre) { return }
    if ($nombre -notmatch $NombreValido -or $nombre -eq "general") {
        Esperar-Tecla "Nombre no válido: '$nombre'" "Usa letras minúsculas, números y guiones, empezando por una letra (máximo 30)."
        return
    }
    if (@(Proyectos | Where-Object { $_.Nombre -eq $nombre }).Count -gt 0) {
        Esperar-Tecla "Ya existe un proyecto llamado '$nombre'" "Elige otro nombre."
        return
    }

    Write-Host ""
    $url = ""
    Nota "¿Partes de un repositorio que ya existe? Pega su dirección"
    Nota "(por ejemplo https://github.com/usuario/repo) o pulsa Enter para empezar de cero."
    $url = Leer "   Repositorio"
    if ($null -eq $url) { exit 0 }
    $url = $url.Trim()
    $redPropia = ""
    if ($url -and (RedEstricta)) {
        Write-Host ""
        Aviso "Para descargarlo, este proyecto necesita internet normal (GitHub, npm y PyPI)"
        Nota "Solo cambia en este proyecto. Puedes volver a estricta después, con la opción I."
        $r = Leer "   ¿Usar internet normal en este proyecto? (S/n)"
        if ($null -eq $r) { exit 0 }
        if ($r.Trim() -match '^[nN]') { return }
        $redPropia = "normal"
    }

    Seccion "¿DÓNDE GUARDAR LOS ARCHIVOS?"
    Opcion 1 "Dentro de Docker"     "Recomendado. Lo más seguro: el agente no llega a nada de tu PC"
    Opcion 2 "Carpeta, solo lectura" "El agente lee una carpeta de Windows pero no puede cambiarla ni borrarla"
    Opcion 3 "Carpeta compartida"   "Lee y escribe en una carpeta de Windows. La que menos aísla"
    Write-Host ""
    $donde = Leer "   Elige 1, 2 o 3 (Enter = 1)"
    if ($null -eq $donde) { exit 0 }
    switch ($donde.Trim()) {
        "2" { if (-not (ElegirCarpeta $nombre "lectura")) { return } }
        "3" { if (-not (ElegirCarpeta $nombre "escritura")) { return } }
    }
    Write-Host ""

    if ($redPropia) { FijarRed $nombre $redPropia }
    if (-not (Encender $nombre)) {
        Remove-Item -LiteralPath (Join-Path $DirProyectos "$nombre.carpeta"), (Join-Path $DirProyectos "$nombre.red") -ErrorAction SilentlyContinue
        Esperar-Tecla "No se pudo crear el proyecto" "Revisa los mensajes de arriba."
        return
    }

    # Cada proyecto tiene su carpeta personal y sus sesiones, y su propia conexión con GitHub.
    if (-not (Aqui $nombre @("ia", "preparar", $url)) -and $url) {
        Write-Host ""
        $r = Leer "   ¿Conectar tu cuenta de GitHub y volver a intentarlo? (S/n)"
        if ($null -eq $r) { exit 0 }
        if ($r.Trim() -notmatch '^[nN]') {
            Write-Host ""
            if (Aqui $nombre @("ia", "github", "--de-nuevo")) { [void](Aqui $nombre @("ia", "preparar", $url)) }
        }
    }
    Write-Host ""
    Leer "   Pulsa Enter para abrir el proyecto" | Out-Null
    MenuProyecto $nombre
}

function BorrarProyecto($lista) {
    Banner
    Paso "BORRAR UN PROYECTO"
    Nota "Se borran el contenedor, todos los archivos del proyecto, sus sesiones y sus copias."
    Nota "No se puede deshacer."
    Nota "Lo que esté subido a GitHub no se pierde."
    Write-Host ""
    $p = Leer "   Nombre del proyecto (Enter para cancelar)"
    if ($null -eq $p) { exit 0 }
    $p = $p.Trim().ToLower()
    if (-not $p) { return }
    if (@($lista | Where-Object { $_.Nombre -eq $p }).Count -eq 0) { Esperar-Tecla "No hay ningún proyecto llamado '$p'" ""; return }

    Write-Host ""
    if (Encender $p) {
        $pendiente = @(Dock exec -u node (Contenedor $p) ia pendiente)
        if ($pendiente.Count -gt 0) {
            Write-Host ""
            Aviso "Este proyecto tiene trabajo que se perdería:"
            foreach ($l in $pendiente) { Nota "- $l" }
            Nota "Para guardarlo, pídele a Claude Code: 'sube todos los cambios a GitHub'."
        }
    }
    Write-Host ""
    $conf = Leer "   Para confirmar, escribe otra vez el nombre del proyecto"
    if ($null -eq $conf) { exit 0 }
    if ($conf.Trim().ToLower() -ne $p) { Esperar-Tecla "Cancelado" "No se ha borrado nada."; return }

    # Nunca "docker compose down -v": borraría también las sesiones y los modelos compartidos.
    Dock rm -f (Contenedor $p) | Out-Null
    Dock volume rm "$(NombreCompose $p)_workspace" | Out-Null
    Dock volume rm "$(NombreCompose $p)_home" | Out-Null
    Dock volume rm "$(NombreCompose $p)_entrada" | Out-Null
    Dock volume rm "$(NombreCompose $p)_copias" | Out-Null
    $carpeta = CarpetaDe $p
    Remove-Item -LiteralPath (Join-Path $DirProyectos "$p.carpeta"), (Join-Path $DirProyectos "$p.red") -ErrorAction SilentlyContinue
    Ok "Proyecto $p borrado"
    if ($carpeta) { Nota "La carpeta compartida $carpeta no se ha tocado: bórrala tú si ya no la quieres." }
    Start-Sleep -Seconds 2
}

function ContenedoresEncendidos {
    return @(Dock ps --format "{{.ID}} {{.Names}}" | Where-Object { $_ -match " $Prefijo(-[a-z0-9-]+)?-(workspace|llamacpp|openwebui)-\d+$" } | ForEach-Object { ($_ -split " ")[0] })
}

# Open WebUI: chat con el modelo local en el navegador. Uno para todos los proyectos.
function AbrirOpenWebUI {
    Banner
    Paso "OPEN WEBUI"
    Nota "Chat con tu modelo local en el navegador. No es un agente: no ve tus proyectos."
    Nota "La primera vez descarga Open WebUI (varios GB) y pide crear una cuenta, que se"
    Nota "guarda solo en este PC."
    Write-Host ""
    $ok = Esperar "Encendiendo Open WebUI" (@("compose") + $Profiles + @("--profile", "openwebui", "up", "-d", "--wait", "openwebui"))
    if (-not $ok) {
        Esperar-Tecla "No se pudo encender Open WebUI" @("Causa habitual: el puerto 3100 está ocupado por otro programa.", "Registro completo: docker compose logs openwebui")
        return
    }
    Start-Process "http://localhost:3100"
    Ok "Abierto en el navegador: http://localhost:3100"
    if (-not $LlamaCpp -and -not (LMStudioActivo)) { Aviso "LM Studio no responde: Open WebUI no verá ningún modelo hasta que lo arranques" }
    Start-Sleep -Seconds 3
}

function PararTodo {
    $ids = ContenedoresEncendidos
    Write-Host ""
    if ($ids.Count -gt 0) { [void](Esperar "Apagando $($ids.Count) contenedor(es)" (@("stop") + $ids)) }
    Ok "Todo apagado. Para volver, ejecuta iniciar.cmd"
    Start-Sleep -Seconds 3
}

# ─── Imagen ───────────────────────────────────────────────────────────────────

function Imagen {
    $i = @(Dock compose config --images | Where-Object { $_ -notmatch "llama" })
    if ($i.Count -gt 0) { return $i[0] }
    return "ghcr.io/abarriuso/bulkhead:$VersionImagen"
}

function VersionDe($imagen) {
    $v = Dock image inspect --format '{{index .Config.Labels `bulkhead.version`}}' $imagen
    if ($LASTEXITCODE -ne 0) { return $null }
    return "$v".Trim()
}

# Descarga la imagen publicada; si no se puede (o es de otra versión), la construye aquí.
function PrepararImagen([switch]$Actualizar) {
    $img = Imagen
    if (-not $Actualizar -and (VersionDe $img) -eq $VersionImagen) { Ok "Imagen del entorno lista"; return $true }
    Nota "Descarga Claude Code, OpenCode y las herramientas (cerca de 1 GB la primera vez)."
    $descargada = Esperar "Descargando el entorno" @("compose", "pull", "workspace") -Silencioso
    # Al actualizar, la imagen que ya había no vale: hay que haberla descargado.
    if (($descargada -or -not $Actualizar) -and (VersionDe $img) -eq $VersionImagen) { Ok "Imagen del entorno lista"; return $true }
    Nota "No hay una versión publicada compatible: se construye en este PC (5-10 minutos)."
    $build = @("compose", "build", "--pull", "workspace")
    if ($Actualizar) { $build = @("compose", "build", "--pull", "--no-cache", "workspace") }
    return (Esperar "Construyendo el entorno" $build)
}

function Actualizar {
    Banner
    Paso "ACTUALIZAR EL ENTORNO"
    Nota "Descarga las últimas versiones de Claude Code, OpenCode y las herramientas."
    Nota "Tus proyectos y sesiones no se tocan."
    Write-Host ""
    if (-not (PrepararImagen -Actualizar)) { Esperar-Tecla "No se pudo actualizar" "Revisa los mensajes de arriba."; return }
    if ($LlamaCpp) { [void](Esperar "Actualizando llama.cpp" @("compose", "--profile", "llamacpp", "pull", "llamacpp")) }
    foreach ($pr in @(Proyectos | Where-Object { $_.Encendido })) { [void](Encender $pr.Nombre) }
    Esperar-Tecla "Entorno actualizado" "Las herramientas que ya estaban abiertas usan la versión anterior hasta que las cierres."
}

function MenuProyectos {
    while ($true) {
        Banner
        if ($script:Nueva) {
            Write-Host ""
            Aviso "Hay una versión nueva de bulkhead ($script:Nueva; tienes la $VersionImagen)"
            Nota "Descárgala e instálala encima: https://github.com/abarriuso/bulkhead/releases/latest"
        }
        $lista = @(Proyectos)
        Seccion "TUS PROYECTOS"
        if ($lista.Count -eq 0) {
            Nota "Todavía no tienes ninguno. Crea el primero con la opción N."
        }
        for ($i = 0; $i -lt $lista.Count; $i++) {
            $pr = $lista[$i]
            Write-Host "     $($i + 1)  " -ForegroundColor Cyan -NoNewline
            Write-Host $pr.Nombre.PadRight(24) -NoNewline
            if ($pr.Encendido) {
                Write-Host "encendido" -ForegroundColor Green -NoNewline
                if ($null -ne $pr.Desplazamiento) { Write-Host ("   http://localhost:{0}" -f (Puertos $pr.Desplazamiento)[0]) -ForegroundColor DarkGray } else { Write-Host "" }
            } else {
                Write-Host "apagado" -ForegroundColor DarkGray
            }
        }
        Write-Host ""
        Opcion "N" "Nuevo proyecto"       "Vacío, de un repositorio o con una carpeta tuya"
        Opcion "B" "Borrar un proyecto"   "Avisa si hay cambios sin subir a GitHub"
        if (Usa "chat") { Opcion "W" "Open WebUI" "Chat con tu modelo local en el navegador" }
        Opcion "R" "Qué uso y requisitos" "Cambia lo que usas y mira qué falta por instalar"
        Opcion "A" "Actualizar"           "Últimas versiones de Claude Code y OpenCode"
        Opcion "P" "Apagar todo"          "Apaga todos los proyectos. No se pierde nada"
        Opcion "0" "Salir"                "Los proyectos encendidos siguen funcionando"
        Write-Host ""
        $op = Leer "   Elige un proyecto (número) o una opción (letra) y pulsa Enter"
        if ($null -eq $op) { return }
        $op = $op.Trim()
        $num = 0
        if ([int]::TryParse($op, [ref]$num) -and $num -ge 1 -and $num -le $lista.Count) {
            MenuProyecto $lista[$num - 1].Nombre
            continue
        }
        switch ($op.ToUpper()) {
            ""  { }
            "N" { NuevoProyecto }
            "B" { if ($lista.Count -gt 0) { BorrarProyecto $lista } else { Esperar-Tecla "No hay proyectos que borrar" "" } }
            "W" { if (Usa "chat") { AbrirOpenWebUI } else { Esperar-Tecla "El chat en el navegador no está activado" "Actívalo con la opción R." } }
            "R" { [void](PantallaRequisitos -Siempre); PrepararDocker; AplicarAhora }
            "A" { Actualizar }
            "P" { PararTodo; return }
            "0" {
                Write-Host ""
                Nota "Los proyectos encendidos siguen funcionando. Para volver, ejecuta iniciar.cmd"
                return
            }
            default { Esperar-Tecla "Opción no válida: '$op'" "Escribe el número de un proyecto o una de las letras y pulsa Enter." }
        }
    }
}


# ─── Qué vas a usar ───────────────────────────────────────────────────────────
# Se guarda en .env (USOS y SERVIDOR_LOCAL). Solo se instala y se abre lo elegido: con
# solo Claude, los proyectos no pueden conectarse a nada del PC (LOCAL_URL=off).

$Catalogo = [ordered]@{
    claude = @("Claude Code",          "El agente de Anthropic, con tu cuenta de Claude (Pro, Max o Team)")
    local  = @("IA local (agente)",    "OpenCode con un modelo que corre en tu PC. Gratis; mejor con NVIDIA")
    chat   = @("Chat en el navegador", "Open WebUI con tu modelo local. No ve tus proyectos")
    vscode = @("VS Code",              "Abrir los proyectos en el editor")
}
$Servidores = [ordered]@{
    lmstudio = "LM Studio"
    ollama   = "Ollama"
    llamacpp = "llama.cpp dentro de Docker (necesita NVIDIA)"
}
$Usos = @()
$Servidor = "lmstudio"
# Salida a internet de los proyectos: "estricta" (solo Anthropic) o "normal" (también
# GitHub, npm y PyPI). Por defecto, estricta.
$Red = "estricta"
$Redes = [ordered]@{
    estricta = @("Estricta", "Solo Anthropic. Sin GitHub, npm ni PyPI: tus datos solo pueden ir a Claude")
    normal   = @("Normal",   "Anthropic, GitHub, npm y PyPI: para programar con repositorios y dependencias")
}
$UrlLocal = "off"
$Mensaje = ""

function TextoEnv {
    if (-not (Test-Path $envPath)) { return "" }
    return ([IO.File]::ReadAllText($envPath, $utf8)) -replace "`r`n", "`n"
}

function LeerEnv($clave) {
    if ((TextoEnv) -match "(?m)^[ \t]*$clave[ \t]*=(.*)$") { return $Matches[1].Trim() }
    return ""
}

function FijarEnv($clave, $valor) {
    $t = TextoEnv
    if ($t -match "(?m)^[ \t]*$clave[ \t]*=") {
        $t = [regex]::Replace($t, "(?m)^[ \t]*$clave[ \t]*=.*$", { param($m) "$clave=$valor" })
    } else {
        if ($t.Length -gt 0 -and -not $t.EndsWith("`n")) { $t += "`n" }
        $t += "$clave=$valor`n"
    }
    [IO.File]::WriteAllText($envPath, $t, $utf8)
}

function Usa($u) { return $script:Usos -contains $u }
function UsaModelo { return (Usa "local") -or (Usa "chat") }

function CargarUsos {
    $script:Usos = @((LeerEnv "USOS") -split "," | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $Catalogo.Contains($_) })
    $s = (LeerEnv "SERVIDOR_LOCAL").ToLower()
    if ($ServidorForzado) { $s = $ServidorForzado }
    $script:Servidor = if ($Servidores.Contains($s)) { $s } else { "lmstudio" }
    $script:Red = if ((LeerEnv "FIREWALL_RED").ToLower() -eq "normal") { "normal" } else { "estricta" }
}

function RedEstricta { return $script:Red -eq "estricta" }

# LOCAL_URL según lo elegido. Un valor propio en .env (otro servidor) se respeta.
function AplicarUsos {
    $script:LlamaCpp = (UsaModelo) -and $script:Servidor -eq "llamacpp"
    $script:Profiles = if ($script:LlamaCpp) { @("--profile", "llamacpp") } else { @() }
    $actual = LeerEnv "LOCAL_URL"
    $porDefecto = @("", "off", "http://host.docker.internal:1234", "http://host.docker.internal:11434", "http://llamacpp:8080", "http://llamacpp:8090")
    if (-not (UsaModelo)) { $url = "off" }
    elseif ($porDefecto -notcontains $actual) { $url = $actual }
    else {
        $url = switch ($script:Servidor) {
            "ollama"   { "http://host.docker.internal:11434" }
            "llamacpp" { "http://llamacpp:8090" }
            default    { "http://host.docker.internal:1234" }
        }
    }
    FijarEnv "LOCAL_URL" $url
    $script:UrlLocal = $url
    FijarEnv "FIREWALL_RED" $script:Red
    FijarEnv "FIREWALL_VSCODE" $(if (Usa "vscode") { "1" } else { "0" })
}

function GuardarUsos {
    FijarEnv "USOS" ($script:Usos -join ",")
    FijarEnv "SERVIDOR_LOCAL" $script:Servidor
    AplicarUsos
}

function ElegirUsos {
    $sel = New-Object Collections.ArrayList
    foreach ($u in $script:Usos) { [void]$sel.Add($u) }
    if ($sel.Count -eq 0) { [void]$sel.Add("claude") }
    $serv = $script:Servidor
    $red = $script:Red
    $claves = @($Catalogo.Keys)
    while ($true) {
        Banner
        Seccion "¿QUÉ VAS A USAR?"
        Nota "Marca solo lo que necesites: cuanto menos actives, menos hay que instalar"
        Nota "y menos puertas tiene el entorno. Puedes cambiarlo cuando quieras."
        Write-Host ""
        for ($i = 0; $i -lt $claves.Count; $i++) {
            $k = $claves[$i]
            $marcado = $sel -contains $k
            Write-Host "     $($i + 1)  " -ForegroundColor Cyan -NoNewline
            Write-Host $(if ($marcado) { "[x] " } else { "[ ] " }) -ForegroundColor $(if ($marcado) { "Green" } else { "DarkGray" }) -NoNewline
            Write-Host $Catalogo[$k][0].PadRight(22) -ForegroundColor $(if ($marcado) { "White" } else { "Gray" }) -NoNewline
            Write-Host $Catalogo[$k][1] -ForegroundColor DarkGray
        }
        $conModelo = ($sel -contains "local") -or ($sel -contains "chat")
        if ($conModelo) {
            Write-Host ""
            Opcion "S" "Servidor del modelo" "$($Servidores[$serv])   (S para cambiar)"
        }
        Write-Host ""
        Opcion "R" "Salida a internet" "$($Redes[$red][0])   (R para cambiar)"
        Nota "                                $($Redes[$red][1])"
        Write-Host ""
        if ($sel -contains "claude" -and -not $conModelo) {
            Ok "Solo Claude: los agentes no pueden conectarse a nada de tu PC"
        } elseif ($conModelo -and $serv -ne "llamacpp") {
            Nota "Con el modelo local, los proyectos pueden conectarse a ese único puerto de tu PC."
        }
        Write-Host ""
        $op = Leer "   Número para marcar o desmarcar, Enter para continuar"
        if ($null -eq $op) { exit 0 }
        $op = $op.Trim().ToUpper()
        $num = 0
        if ($op -eq "") {
            if (-not (($sel -contains "claude") -or $conModelo)) {
                Esperar-Tecla "Elige al menos una IA" "Claude Code, IA local o chat en el navegador."
                continue
            }
            $script:Usos = @($claves | Where-Object { $sel -contains $_ })
            $script:Servidor = $serv
            $script:Red = $red
            GuardarUsos
            return
        } elseif ($op -eq "R") {
            $red = if ($red -eq "estricta") { "normal" } else { "estricta" }
        } elseif ($op -eq "S" -and $conModelo) {
            $lista = @($Servidores.Keys)
            $serv = $lista[([array]::IndexOf($lista, $serv) + 1) % $lista.Count]
        } elseif ([int]::TryParse($op, [ref]$num) -and $num -ge 1 -and $num -le $claves.Count) {
            $k = $claves[$num - 1]
            if ($sel -contains $k) { $sel.Remove($k) } else { [void]$sel.Add($k) }
        } else {
            Esperar-Tecla "Opción no válida: '$op'" "Escribe un número de la lista, o Enter para continuar."
        }
    }
}

# ─── Requisitos ───────────────────────────────────────────────────────────────
# Cada requisito: ok (verde), falta (rojo), espera (depende de otro), aviso (recomendado)
# o info. Los que tienen arreglo llevan una acción que se lanza con su número.

function Req($nombre, $estado, $detalle, $accionTexto = "", $accion = $null, [switch]$Opcional) {
    return [pscustomobject]@{ Nombre = $nombre; Estado = $estado; Detalle = $detalle; AccionTexto = $accionTexto; Accion = $accion; Opcional = [bool]$Opcional }
}

# Lo que se acaba de instalar no está en el PATH de esta ventana.
function RefrescarPath {
    $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
}

function Primero([string[]]$rutas) {
    return ($rutas | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)
}

function Instalar($id, $web) {
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Start-Process winget -ArgumentList @("install", "-e", "--id", $id, "--source", "winget")
        $script:Mensaje = "Instalando en otra ventana. Cuando termine, esta lista se actualiza sola."
    } else {
        Start-Process $web
        $script:Mensaje = "Se ha abierto la página de descarga en el navegador."
    }
}

function ExeDockerDesktop {
    return Primero @((Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"),
                     (Join-Path $env:LOCALAPPDATA "Programs\DockerDesktop\Docker Desktop.exe"))
}

function EstadoDocker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        if (ExeDockerDesktop) { return "parado" }
        return "sin-instalar"
    }
    $os = Dock info --format "{{.OSType}}"
    if ($LASTEXITCODE -ne 0) { return "parado" }
    if ("$os".Trim() -ne "linux") { return "windows" }
    return "ok"
}

$Cache = @{}
function Cacheado($clave, $segundos, [scriptblock]$calculo) {
    $c = $script:Cache[$clave]
    if ($c -and ((Get-Date) - $c.T).TotalSeconds -lt $segundos) { return $c.V }
    $v = & $calculo
    $script:Cache[$clave] = @{ T = (Get-Date); V = $v }
    return $v
}

function VirtualizacionActiva {
    return Cacheado "virt" 3600 {
        try {
            if ((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).HypervisorPresent) { return $true }
            return [bool](Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).VirtualizationFirmwareEnabled
        } catch { return $true }
    }
}

function WslInstalado {
    return Cacheado "wsl" 15 {
        if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { return $false }
        $null | & wsl.exe --status *> $null
        return ($LASTEXITCODE -eq 0)
    }
}

function GpuNvidia {
    return Cacheado "gpu" 3600 {
        try { return (Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.Name -match "NVIDIA" } | Select-Object -First 1).Name } catch { return $null }
    }
}

function LlegaAnthropic {
    return Cacheado "anthropic" 60 {
        try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 -Method Head "https://api.anthropic.com" -ErrorAction Stop | Out-Null; return $true }
        catch { return [bool]$_.Exception.Response }
    }
}

# Servidor del modelo visto desde Windows: Activo y la lista de modelos (sin embeddings).
function ModelosPC {
    $url = $script:UrlLocal -replace "host\.docker\.internal", "localhost"
    try {
        $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 2 "$url/v1/models" -ErrorAction Stop
        return [pscustomobject]@{ Activo = $true; Modelos = @($r.data | ForEach-Object { $_.id } | Where-Object { $_ -notmatch "embed" }) }
    } catch { return [pscustomobject]@{ Activo = $false; Modelos = @() } }
}

function LmsExe { return Primero @((Join-Path $HOME ".lmstudio\bin\lms.exe"), (Join-Path $HOME ".cache\lm-studio\bin\lms.exe")) }
function LMStudioExe {
    return Primero @((Join-Path $env:LOCALAPPDATA "Programs\LM Studio\LM Studio.exe"),
                     (Join-Path $env:LOCALAPPDATA "Programs\lm-studio\LM Studio.exe"),
                     (Join-Path $env:ProgramFiles "LM Studio\LM Studio.exe"))
}
function OllamaExe {
    $c = Get-Command ollama -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return Primero @((Join-Path $env:LOCALAPPDATA "Programs\Ollama\ollama.exe"))
}
function CodeInstalado {
    if (Get-Command code -ErrorAction SilentlyContinue) { return $true }
    return [bool](Primero @((Join-Path $env:LOCALAPPDATA "Programs\Microsoft VS Code\Code.exe"), (Join-Path $env:ProgramFiles "Microsoft VS Code\Code.exe")))
}

function RequisitosModelo($docker) {
    $r = @()
    $gpu = GpuNvidia
    if ($script:Servidor -eq "llamacpp") {
        if ($gpu) { $r += Req "Tarjeta gráfica NVIDIA" "ok" $gpu }
        else { $r += Req "Tarjeta gráfica NVIDIA" "falta" "llama.cpp en Docker necesita una NVIDIA. Sin ella, elige LM Studio u Ollama (E)" }
        if ($docker -ne "ok") { $r += Req "llama.cpp con el modelo" "espera" "Cuando Docker esté en marcha"; return $r }
        $salud = "$(Dock inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$Prefijo-llamacpp-1")".Trim()
        switch ($salud) {
            "healthy"   { $r += Req "llama.cpp con el modelo" "ok" "En marcha" }
            "starting"  { $r += Req "llama.cpp con el modelo" "espera" "Arrancando; la primera vez descarga el modelo (varios GB)" }
            ""          { $r += Req "llama.cpp con el modelo" "falta" "No está arrancado" "Arrancar llama.cpp (la primera vez descarga el modelo)" {
                              if (-not (Esperar "Arrancando llama.cpp" @("compose", "--profile", "llamacpp", "up", "-d", "llamacpp"))) {
                                  Nota "Comprueba que Docker ve la tarjeta gráfica (MANUAL.md, Local model)."; Leer "   Pulsa Enter" | Out-Null } } }
            default     { $r += Req "llama.cpp con el modelo" "falta" "Estado: $salud. Mira: docker compose logs llamacpp" "Volver a arrancarlo" {
                              [void](Esperar "Arrancando llama.cpp" @("compose", "--profile", "llamacpp", "up", "-d", "--force-recreate", "llamacpp")) } }
        }
        return $r
    }

    if ($gpu) { $r += Req "Tarjeta gráfica NVIDIA" "ok" $gpu -Opcional }
    else { $r += Req "Tarjeta gráfica NVIDIA" "aviso" "No se encuentra: el modelo irá en el procesador, mucho más lento" -Opcional }

    $estado = ModelosPC
    $propio = $script:UrlLocal -notmatch "host\.docker\.internal:(1234|11434)$"
    if ($propio) {
        if ($estado.Activo) { $r += Req "Servidor del modelo" "ok" "Responde en $($script:UrlLocal) (definido en .env)" }
        else { $r += Req "Servidor del modelo" "falta" "No responde en $($script:UrlLocal) (definido en .env)" }
    } elseif ($script:Servidor -eq "ollama") {
        $exe = OllamaExe
        if (-not $exe) {
            $r += Req "Ollama instalado" "falta" "No está instalado" "Instalar Ollama" { Instalar "Ollama.Ollama" "https://ollama.com/download" }
            $r += Req "Ollama en marcha" "espera" "Primero hay que instalarlo"
            $r += Req "Un modelo descargado" "espera" "Primero hay que instalarlo"
            return $r
        }
        $r += Req "Ollama instalado" "ok" "Instalado"
        if (-not $estado.Activo) {
            $r += Req "Ollama en marcha" "falta" "No responde en el puerto 11434" "Arrancar Ollama" {
                Start-Process $exe -ArgumentList "serve" -WindowStyle Hidden
                $script:Mensaje = "Arrancando Ollama..." }
            $r += Req "Un modelo descargado" "espera" "Cuando Ollama esté en marcha"
            return $r
        }
        $r += Req "Ollama en marcha" "ok" "Responde en el puerto 11434"
        if ($estado.Modelos.Count -gt 0) { $r += Req "Un modelo descargado" "ok" ($estado.Modelos -join ", ") }
        else {
            $r += Req "Un modelo descargado" "falta" "Ollama no tiene ningún modelo" "Descargar un modelo" {
                $m = Leer "   Modelo a descargar (Enter = qwen3:8b; más en https://ollama.com/library)"
                if ($null -eq $m) { exit 0 }
                $m = $m.Trim(); if (-not $m) { $m = "qwen3:8b" }
                Start-Process $exe -ArgumentList @("pull", $m)
                $script:Mensaje = "Descargando $m en otra ventana." }
        }
    } else {
        $app = LMStudioExe
        $lms = LmsExe
        if (-not $app -and -not $lms) {
            $r += Req "LM Studio instalado" "falta" "No está instalado" "Instalar LM Studio" { Instalar "ElementLabs.LMStudio" "https://lmstudio.ai" }
            $r += Req "Servidor de LM Studio" "espera" "Primero hay que instalarlo"
            $r += Req "Un modelo descargado" "espera" "Primero hay que instalarlo"
            return $r
        }
        $r += Req "LM Studio instalado" "ok" "Instalado"
        if (-not $estado.Activo) {
            $r += Req "Servidor de LM Studio" "falta" "No responde en el puerto 1234" "Arrancar el servidor" {
                if ($lms) { Start-Process $lms -ArgumentList @("server", "start") -WindowStyle Hidden; $script:Mensaje = "Arrancando el servidor de LM Studio..." }
                else { Start-Process $app; $script:Mensaje = "En LM Studio: pestaña Developer -> Start Server." } }
            $r += Req "Un modelo descargado" "espera" "Cuando el servidor esté en marcha"
            return $r
        }
        $r += Req "Servidor de LM Studio" "ok" "Responde en el puerto 1234"
        if ($estado.Modelos.Count -gt 0) { $r += Req "Un modelo descargado" "ok" (($estado.Modelos | Select-Object -First 3) -join ", ") }
        else {
            $r += Req "Un modelo descargado" "falta" "LM Studio no tiene ningún modelo" "Abrir LM Studio para descargar uno" {
                if ($app) { Start-Process $app }
                $script:Mensaje = "En LM Studio: pestaña Discover, busca 'Qwen3.5 9B' y descárgalo." }
        }
    }
    return $r
}

function Requisitos {
    $r = @()
    $d = EstadoDocker
    if ($d -in "sin-instalar", "parado") {
        if (VirtualizacionActiva) { $r += Req "Virtualización" "ok" "Activada en el procesador" }
        else { $r += Req "Virtualización" "falta" "Desactivada: hay que activarla en la BIOS (Intel VT-x o AMD-V). Ver INSTALL.md" }
        if (WslInstalado) { $r += Req "Subsistema de Linux (WSL)" "ok" "Instalado" }
        else {
            $r += Req "Subsistema de Linux (WSL)" "falta" "Lo necesita Docker Desktop" "Instalar WSL (pide permiso de administrador)" {
                Start-Process wsl.exe -ArgumentList @("--install", "--no-distribution") -Verb RunAs
                $script:Mensaje = "Cuando termine de instalar WSL, reinicia el ordenador y vuelve a abrir iniciar.cmd." }
        }
    }
    switch ($d) {
        "sin-instalar" {
            $r += Req "Docker Desktop" "falta" "No está instalado" "Instalar Docker Desktop" {
                Instalar "Docker.DockerDesktop" "https://www.docker.com/products/docker-desktop/"
                $script:Mensaje += " Al terminar, reinicia el ordenador." }
            $r += Req "Docker en marcha" "espera" "Primero hay que instalarlo"
        }
        "parado" {
            $r += Req "Docker Desktop" "ok" "Instalado"
            $r += Req "Docker en marcha" "falta" "Docker Desktop no está abierto (o está arrancando)" "Abrir Docker Desktop" {
                $exe = ExeDockerDesktop
                if ($exe) { Start-Process $exe; $script:Mensaje = "Abriendo Docker Desktop. La primera vez puede tardar un par de minutos." } }
        }
        "windows" {
            $r += Req "Docker Desktop" "ok" "Instalado"
            $r += Req "Docker en marcha" "falta" "Está en modo 'contenedores de Windows'" "Cambiar a contenedores de Linux" {
                $cli = Join-Path $env:ProgramFiles "Docker\Docker\DockerCli.exe"
                if (Test-Path $cli) { & $cli -SwitchLinuxEngine }
                else { $script:Mensaje = "Clic derecho en el icono de Docker (junto al reloj) -> Switch to Linux containers." } }
        }
        default {
            $r += Req "Docker Desktop" "ok" "Instalado"
            $r += Req "Docker en marcha" "ok" "Funcionando"
            $null = Dock compose version
            if ($LASTEXITCODE -ne 0) {
                $r += Req "Docker Compose" "falta" "Docker no encuentra 'docker compose'. Actualiza o reinstala Docker Desktop" "Actualizar Docker Desktop" {
                    Instalar "Docker.DockerDesktop" "https://www.docker.com/products/docker-desktop/" }
                $d = "sin-compose"
            }
        }
    }
    if ($d -ne "ok") { $r += Req "Entorno aislado" "espera" "Cuando Docker esté en marcha" }
    elseif ((VersionDe (Imagen)) -eq $VersionImagen) { $r += Req "Entorno aislado" "ok" "Listo (versión $VersionImagen)" }
    else {
        $r += Req "Entorno aislado" "falta" "Hay que descargarlo (cerca de 1 GB)" "Descargar el entorno" {
            if (-not (PrepararImagen)) { Nota "Causas habituales: sin conexión a internet o poco espacio en disco."; Leer "   Pulsa Enter" | Out-Null } }
    }

    if (Usa "claude") {
        if (LlegaAnthropic) { $r += Req "Conexión con Anthropic" "ok" "Se llega a api.anthropic.com" }
        else { $r += Req "Conexión con Anthropic" "falta" "No se llega a api.anthropic.com: revisa la conexión a internet" }
        $r += Req "Cuenta de Claude" "info" "Pro, Max o Team. Se inicia sesión en cada proyecto la primera vez"
    }
    if (UsaModelo) { $r += @(RequisitosModelo $d) }
    if (Usa "chat") {
        $img = "ghcr.io/open-webui/open-webui:v0.12.4"
        if ($d -ne "ok") { $r += Req "Open WebUI" "espera" "Cuando Docker esté en marcha" }
        else {
            $null = Dock image inspect --format "{{.Id}}" $img
            if ($LASTEXITCODE -eq 0) { $r += Req "Open WebUI" "ok" "Descargado" }
            else { $r += Req "Open WebUI" "falta" "Hay que descargarlo (varios GB)" "Descargar Open WebUI" {
                       [void](Esperar "Descargando Open WebUI" @("compose", "--profile", "openwebui", "pull", "openwebui")) } }
        }
    }
    if (Usa "vscode") {
        if (CodeInstalado) { $r += Req "VS Code" "ok" "Instalado" }
        else { $r += Req "VS Code" "falta" "No está instalado" "Instalar VS Code" { Instalar "Microsoft.VisualStudioCode" "https://code.visualstudio.com" } }
    }
    return $r
}

function DibujarRequisitos($items, $acciones, $listo) {
    Banner
    Seccion "LO QUE VAS A USAR"
    Write-Host "     " -NoNewline
    Write-Host (($script:Usos | ForEach-Object { $Catalogo[$_][0] }) -join "  ·  ") -NoNewline
    if (UsaModelo) { Write-Host "   ($($Servidores[$script:Servidor]))" -ForegroundColor DarkGray } else { Write-Host "" }
    Seccion "LO QUE NECESITAS"
    foreach ($it in $items) {
        $marca, $fondo, $texto = switch ($it.Estado) {
            "ok"     { " OK ", "Green", "Black" }
            "falta"  { " NO ", "Red", "White" }
            "aviso"  { " !! ", "Yellow", "Black" }
            "info"   { " i  ", "DarkCyan", "White" }
            default  { " .. ", "DarkGray", "White" }
        }
        Write-Host "   " -NoNewline
        Write-Host $marca -BackgroundColor $fondo -ForegroundColor $texto -NoNewline
        Write-Host ("  " + $it.Nombre.PadRight(28)) -NoNewline
        Write-Host $it.Detalle -ForegroundColor $(if ($it.Estado -eq "falta") { "Gray" } else { "DarkGray" })
        $i = [array]::IndexOf($acciones, $it)
        if ($i -ge 0) {
            Write-Host "            " -NoNewline
            Write-Host " $($i + 1) " -BackgroundColor DarkCyan -ForegroundColor White -NoNewline
            Write-Host "  $($it.AccionTexto)" -ForegroundColor Cyan
        }
    }
    Write-Host ""
    if ($script:Mensaje) { Aviso $script:Mensaje; Write-Host "" }
    if ($listo) {
        Write-Host "   Todo listo." -ForegroundColor Green -NoNewline
        Write-Host "  Pulsa Enter para continuar." -ForegroundColor White
    } else {
        Nota "La lista se comprueba sola cada pocos segundos hasta que todo esté en verde."
        if ($acciones.Count -gt 0) { Nota "Pulsa el número de una acción para arreglarlo." }
    }
    Write-Host ""
    Opcion "E" "Elegir qué usar" "Cambia lo que vas a usar"
    Opcion "0" "Salir" ""
}

# Espera una tecla hasta $segundos. Sin consola interactiva, lee una línea.
function Tecla($segundos) {
    if ($null -ne $ModoEntrada) {
        try { [void][Win32.Consola]::SetConsoleMode([Win32.Consola]::GetStdHandle(-10), $ModoEntrada) } catch { }
    }
    try {
        $fin = (Get-Date).AddSeconds($segundos)
        while ((Get-Date) -lt $fin) {
            if ([Console]::KeyAvailable) { return [string]([Console]::ReadKey($true).KeyChar) }
            Start-Sleep -Milliseconds 100
        }
        return $null
    } catch {
        $l = Read-Host "   Opción"
        if ($null -eq $l) { exit 0 }
        if ($l -eq "") { return "`r" }
        return $l.Trim()
    }
}

# Devuelve $true cuando todo lo obligatorio está en verde, $false si se sale. Si ya lo está
# al entrar y no se pide -Siempre, no se muestra.
function PantallaRequisitos([switch]$Siempre) {
    $script:Mensaje = ""
    $firma = $null
    while ($true) {
        RefrescarPath
        $items = @(Requisitos)
        $pendientes = @($items | Where-Object { $_.Estado -in "falta", "espera" -and -not $_.Opcional })
        $listo = $pendientes.Count -eq 0
        if ($listo -and -not $Siempre -and $null -eq $firma) { return $true }
        $acciones = @($items | Where-Object { $_.Accion -and $_.Estado -in "falta", "aviso" } | Select-Object -First 9)
        $f = (($items | ForEach-Object { "$($_.Nombre)|$($_.Estado)|$($_.Detalle)" }) -join ";") + $script:Mensaje
        if ($f -ne $firma) { DibujarRequisitos $items $acciones $listo; $firma = $f }
        $t = Tecla 4
        if ($null -eq $t) { continue }
        if ($t -eq "`r" -or $t -eq "`n") { if ($listo) { return $true } else { continue } }
        if ($t -eq "0") { return $false }
        if ($t -in "e", "E") { ElegirUsos; $script:Mensaje = ""; $firma = ""; continue }
        $n = 0
        if ([int]::TryParse($t, [ref]$n) -and $n -ge 1 -and $n -le $acciones.Count) {
            Write-Host ""
            $script:Mensaje = ""
            & $acciones[$n - 1].Accion
            $script:Cache.Remove("anthropic"); $script:Cache.Remove("wsl")
            $firma = ""
        }
    }
}

# Con Docker en marcha: la huella de la clave de API y llama.cpp solo si se usa.
function PrepararDocker {
    # La clave solo se toma de .env, no de una variable ANTHROPIC_API_KEY de Windows.
    Remove-Item Env:ANTHROPIC_API_KEY -ErrorAction SilentlyContinue
    # Compose no recrea un contenedor si solo cambia un secreto: una huella de la clave en
    # una etiqueta hace que el proyecto se recree cuando se añade o cambia la clave.
    $clave = "$(@(Dock compose config --environment) | Where-Object { $_ -like 'ANTHROPIC_API_KEY=*' } | Select-Object -First 1)"
    $clave = $clave -replace "^ANTHROPIC_API_KEY=", ""
    $env:CLAVE_HUELLA = ""
    if ($clave) {
        $sha = [Security.Cryptography.SHA256]::Create()
        $env:CLAVE_HUELLA = (-join ($sha.ComputeHash($utf8.GetBytes($clave)) | ForEach-Object { $_.ToString("x2") })).Substring(0, 16)
    }
    if (-not $script:LlamaCpp) { $null | docker compose --profile llamacpp stop llamacpp *> $null }
    if (-not (Usa "chat")) { $null | docker compose --profile openwebui stop openwebui *> $null }
}

# ─── Arranque ─────────────────────────────────────────────────────────────────

Banner
if (-not (Test-Path (Join-Path $PSScriptRoot "docker-compose.yml"))) {
    Write-Host ""
    Fallo "Faltan archivos junto a este script"
    Nota "Parece que lo has abierto desde dentro del ZIP sin extraerlo."
    Nota "Clic derecho en el ZIP -> Extraer todo, y ejecuta iniciar.cmd desde la carpeta extraída."
    exit 1
}

if (-not (Test-Path $envPath)) { Copy-Item (Join-Path $PSScriptRoot ".env.example") $envPath -ErrorAction Stop }
# docker-compose.yml entrega la clave como secreto y Compose exige que la variable exista.
if ((TextoEnv) -notmatch "(?m)^[ \t]*(export[ \t]+)?ANTHROPIC_API_KEY[ \t]*[=:]") { FijarEnv "ANTHROPIC_API_KEY" "" }

CargarUsos
if ($Elegir -or $Usos.Count -eq 0) { ElegirUsos } else { AplicarUsos }

if (-not (PantallaRequisitos)) {
    Write-Host ""
    Nota "Cuando quieras seguir, vuelve a ejecutar iniciar.cmd: la lista recuerda lo que elegiste."
    exit 0
}
PrepararDocker
$script:Nueva = VersionNueva
AplicarAhora
MenuProyectos
