# Las pantallas de iniciar.ps1 caben en una ventana de 80 o 120 columnas y 30 líneas, con
# todo activado y nombres de 30 letras. No necesita Docker: sus respuestas son de mentira.
$ErrorActionPreference = "Stop"
$err = $null; $tok = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path (Split-Path $PSScriptRoot) "iniciar.ps1"), [ref]$tok, [ref]$err)
# Solo las funciones y las tablas de textos: no arranca el lanzador.
foreach ($s in $ast.EndBlock.Statements) {
    $tabla = $s -is [Management.Automation.Language.AssignmentStatementAst] -and "$($s.Left)" -in '$Catalogo', '$Servidores', '$Redes', '$NombreRed'
    if ($tabla -or $s -is [Management.Automation.Language.FunctionDefinitionAst]) { Invoke-Expression $s.Extent.Text }
}

$Largo = "un-proyecto-con-treinta-letras"
$Usos = @("claude", "local", "chat", "vscode"); $Red = "normal"; $Servidor = "llamacpp"
$Nueva = "99"; $VersionImagen = "10"; $Mensaje = ""
# Una carpeta vacía: ningún proyecto tiene red ni carpeta propias.
$DirProyectos = Join-Path ([IO.Path]::GetTempPath()) "bulkhead-sin-proyectos"

$Pantalla = ""
function Write-Host($Object = "", $ForegroundColor, $BackgroundColor, [switch]$NoNewline) {
    $script:Pantalla += "$Object" + $(if (-not $NoNewline) { "`n" })
}
function Clear-Host { $script:Pantalla = "" }
function AnchoVentana { return $Columnas }
function Limpiar { $script:Pantalla = "" }
function Leer($texto) { $script:Pantalla += "${texto}: "; return $script:Respuesta }
function Encender { return $true }
function Proyectos { foreach ($n in "web", $Largo) { [pscustomobject]@{ Nombre = $n; Encendido = $true; Desplazamiento = 1 } } }
function Dock { "qwen3.6-35b-a3b|sin configurar|" }
function Copias { foreach ($d in 10..24) { "2026-01-${d}_101500_antes-de-restaurar|1,2 MB" } }
function RequisitosDePrueba {
    $r = foreach ($n in "Docker Desktop", "Docker en marcha", "Entorno aislado", "Conexión con Anthropic", "LM Studio instalado", "Open WebUI", "VS Code") { Req $n "ok" "Instalado" }
    $r += Req "Cuenta de Claude" "info" "Pro, Max o Team. Se inicia sesión en cada proyecto la primera vez"
    $r += Req "Tarjeta gráfica NVIDIA" "aviso" "No se encuentra: el modelo irá en el procesador, mucho más lento"
    $falta = Req "Un modelo descargado" "falta" "LM Studio no tiene ningún modelo" "Abrir LM Studio para descargar uno" { }
    DibujarRequisitos ($r + $falta) @($falta) $false
}

$fallos = 0
function Probar($nombre, $respuesta, [scriptblock]$dibujar) {
    foreach ($Columnas in 80, 120) {
        $script:Respuesta = $respuesta
        $script:Pantalla = ""
        $null = & $dibujar
        $lineas = $script:Pantalla.TrimEnd("`n") -split "`n"
        $ancho = ($lineas | Measure-Object -Property Length -Maximum).Maximum
        $mal = $ancho -ge $Columnas -or $lineas.Count -gt 30 -or $script:Pantalla.Contains("${Largo}encendido")
        if ($mal) { $script:fallos = 1; Write-Output $script:Pantalla }
        Write-Output "$(if ($mal) { 'MAL' } else { 'ok ' }) $nombre a $Columnas columnas: ocupa $ancho x $($lineas.Count)"
    }
}
Probar "proyectos" "0" { MenuProyectos }
Probar "proyecto" "0" { MenuProyecto $Largo }
Probar "copias" "0" { MenuCopias $Largo }
Probar "internet" "0" { MenuRed $Largo }
Probar "archivos" "0" { MenuArchivos $Largo }
Probar "requisitos" "" { RequisitosDePrueba }
function GuardarUsos { }
Probar "qué usar" "" { ElegirUsos }
exit $fallos
