# Genera instalador\bulkhead.ico: un escudo dividido en compartimentos estancos (los
# mamparos, "bulkheads", de un barco) sobre un cuadrado redondeado. Tamaños 16 a 256,
# cada uno en PNG dentro del .ico (válido desde Windows Vista).
#   powershell -NoProfile -File instalador\icono.ps1
Add-Type -AssemblyName System.Drawing

function Redondeado($x, $y, $w, $h, $r) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

function Escudo($s) {
    # Escudo en coordenadas de 0 a 1, escalado a $s.
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $pt = { param($x, $y) New-Object Drawing.PointF ([float]($x * $s)), ([float]($y * $s)) }
    $p.AddLine((& $pt 0.50 0.17), (& $pt 0.79 0.27))
    $p.AddBezier((& $pt 0.79 0.27), (& $pt 0.80 0.58), (& $pt 0.70 0.74), (& $pt 0.50 0.85))
    $p.AddBezier((& $pt 0.50 0.85), (& $pt 0.30 0.74), (& $pt 0.20 0.58), (& $pt 0.21 0.27))
    $p.CloseFigure()
    return $p
}

function Png($s) {
    $bmp = New-Object Drawing.Bitmap $s, $s
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = "AntiAlias"
    $g.Clear([Drawing.Color]::Transparent)
    $margen = [math]::Max(0, [math]::Round($s * 0.03))
    $fondo = Redondeado $margen $margen ($s - 2 * $margen) ($s - 2 * $margen) ($s * 0.22)
    $degradado = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.Point 0, 0), (New-Object Drawing.Point 0, $s), ([Drawing.Color]::FromArgb(255, 22, 58, 94)), ([Drawing.Color]::FromArgb(255, 10, 30, 52))
    $g.FillPath($degradado, $fondo)
    $escudo = Escudo $s
    $g.FillPath((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, 56, 196, 168))), $escudo)
    if ($s -ge 32) {
        # Mamparos: dos líneas verticales que dividen el escudo en compartimentos.
        $g.SetClip($escudo)
        $grosor = [float]([math]::Max(1.5, $s * 0.045))
        $linea = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(255, 10, 30, 52)), $grosor
        foreach ($x in 0.41, 0.59) { $g.DrawLine($linea, [float]($x * $s), [float](0.10 * $s), [float]($x * $s), [float](0.95 * $s)) }
        $g.ResetClip()
    }
    $g.DrawPath((New-Object Drawing.Pen ([Drawing.Color]::White), ([float]([math]::Max(1, $s * 0.035)))), $escudo)
    $g.Dispose()
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    return , $ms.ToArray()
}

$tamanos = 16, 24, 32, 48, 64, 128, 256
$imagenes = @($tamanos | ForEach-Object { , (Png $_) })
$salida = Join-Path $PSScriptRoot "bulkhead.ico"
$fs = [IO.File]::Create($salida)
$w = New-Object IO.BinaryWriter $fs
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$tamanos.Count)
$offset = 6 + 16 * $tamanos.Count
for ($i = 0; $i -lt $tamanos.Count; $i++) {
    $t = $tamanos[$i]
    $w.Write([byte]($t % 256)); $w.Write([byte]($t % 256))  # 256 se escribe como 0
    $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$imagenes[$i].Length); $w.Write([uint32]$offset)
    $offset += $imagenes[$i].Length
}
foreach ($img in $imagenes) { $w.Write($img) }
$w.Close()
# Vista previa grande para revisarlo.
[IO.File]::WriteAllBytes((Join-Path $PSScriptRoot "bulkhead.png"), (Png 256))
"Icono creado: $salida"
