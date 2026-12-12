<#
    vpn-icons.ps1 - значки в стиле Windows 11: глифы системного шрифта Segoe Fluent Icons
    на плитках (кнопки, отправитель уведомлений) и в трее.

    Подключается точкой (dot-source) из install-buttons.ps1 и vpn-tray.ps1. Только рисует
    картинки и держит имя отправителя уведомлений; схему, сеть и задачи не трогает.
    Коды глифов и цвета - как в макете prototypes/maket-win11.html.

    Оттенки акцента спрашивает у самой системы (UISettings.GetColorValue); реестр с палитрой
    акцента не разбирается - по его порядку цветов легко уйти на шаг темнее.
#>
Add-Type -AssemblyName System.Drawing

$script:VpnGlyph = @{ vpn = 0xE705; on = 0xE7E8; off = 0xEE95; status = 0xE946; fix = 0xE7BA }
$script:VpnTileColor = @{ on = (40, 190, 100); off = (205, 70, 60); status = (50, 120, 215); fix = (240, 150, 20) }

# Отправитель родных уведомлений Windows - «VPN» со своим значком. Приложению без установщика
# для этого нужна личность: запись в HKCU\Software\Classes\AppUserModelId (так Windows сам
# подписывает всплывашки трея). Запись в меню «Пуск» не нужна.
$script:VpnToastAumid = 'SvvineMind.AiVps'
$script:VpnToastName  = 'VPN'
$script:VpnIconDir    = Join-Path (Join-Path $env:USERPROFILE '.ai-vps') 'icons'
$script:VpnToastIcon  = Join-Path $script:VpnIconDir 'vpn.png'
$script:VpnToastIdKey = 'HKCU:\Software\Classes\AppUserModelId\' + $script:VpnToastAumid

function Get-VpnAccent {
    # Акцент системы и два оттенка для «включено»: Dark1 - на светлой панели задач, Light2 - на тёмной.
    # Так же красит акцентом WinUI. Если WinRT недоступен - стандартный акцент Windows (#0078D4).
    $fallback = @{ Accent = '#0078D4'; Dark1 = '#005A9E'; Light2 = '#76B9ED' }
    $out = @{}
    try {
        [Windows.UI.ViewManagement.UISettings, Windows.UI.ViewManagement, ContentType = WindowsRuntime] | Out-Null
        $u = New-Object Windows.UI.ViewManagement.UISettings
        $t = [Windows.UI.ViewManagement.UIColorType]
        $out.Accent = $u.GetColorValue($t::Accent)
        $out.Dark1  = $u.GetColorValue($t::AccentDark1)
        $out.Light2 = $u.GetColorValue($t::AccentLight2)
    } catch { $out = $fallback }
    foreach ($k in 'Accent', 'Dark1', 'Light2') {
        $c = $out[$k]
        if ($c -isnot [System.Drawing.Color]) { $c = [System.Drawing.ColorTranslator]::FromHtml($c) }
        $out[$k] = [System.Drawing.Color]::FromArgb(255, $c.R, $c.G, $c.B)
    }
    [pscustomobject]@{ Accent = $out.Accent; Dark1 = $out.Dark1; Light2 = $out.Light2 }
}

function Test-VpnTaskbarLight {
    # Тема панели задач и области скрытых значков: светлая, только если в системе явно включена.
    $v = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name SystemUsesLightTheme -ErrorAction SilentlyContinue
    [bool]($null -ne $v -and $v.SystemUsesLightTheme -eq 1)
}

function New-VpnGlyphPath {
    # Контур глифа Segoe Fluent Icons. Рамка знака (em) со стороной $Em начинается в ($X, $Y).
    # У этого шрифта подъём и спуск строки равны em, поэтому глиф стоит в рамке ровно так,
    # как в макете при line-height: 1.
    param([int]$Code, [single]$Em, [single]$X = 0, [single]$Y = 0)
    $family = $null
    foreach ($name in 'Segoe Fluent Icons', 'Segoe MDL2 Assets') {
        try { $family = New-Object System.Drawing.FontFamily $name; break } catch { }
    }
    if ($null -eq $family) { $family = [System.Drawing.FontFamily]::GenericSansSerif }
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddString([string][char]$Code, $family, [System.Drawing.FontStyle]::Regular, $Em, (New-Object System.Drawing.PointF $X, $Y), [System.Drawing.StringFormat]::GenericTypographic)
    $family.Dispose()
    $path
}

function New-VpnRoundedRect {
    # Прямоугольник со скруглёнными углами (форма плитки).
    param([single]$X, [single]$Y, [single]$Width, [single]$Height, [single]$Radius)
    $d = 2 * $Radius
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.StartFigure()
    $path.AddArc($X + $Width - $d, $Y, $d, $d, 270, 90)
    $path.AddArc($X + $Width - $d, $Y + $Height - $d, $d, $d, 0, 90)
    $path.AddArc($X, $Y + $Height - $d, $d, $d, 90, 90)
    $path.AddArc($X, $Y, $d, $d, 180, 90)
    $path.CloseFigure()
    $path
}

function New-IconTile {
    # Плитка в форме значка приложений Windows 11 с белым глифом.
    # Kind: on | off | status | fix | vpn. vpn - акцент системы, оттенок в -Accent.
    # $Size - сторона кадра в пикселях. До 32 px плитка занимает кадр целиком, как мелкие
    # значки Windows; от 40 px и крупнее под ней оставлено место под тень, как у значков приложений.
    # Пропорции как в макете: радиус 9/48 и глиф 25/48 от стороны плитки.
    param([string]$Kind, [int]$Size, [System.Drawing.Color]$Accent = [System.Drawing.Color]::Empty)
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $plate = $Size - 1.0; $x = 0.5; $y = 0.5; $shadow = 0; $drop = 0.0
    if ($Size -ge 40) {
        # Тень макета: сдвиг 2 и размытие 5 при плитке 48, прозрачностью 28 %.
        $k = $Size / 48.0
        $shadow = [int][math]::Round(5 * $k); $drop = 2 * $k
        $m = $shadow + 1
        $plate = $Size - 2 * $m
        $x = $m; $y = ($Size - $plate - $drop) / 2
    }
    $radius = 9 * $plate / 48.0
    if ($shadow -gt 0) {
        # Размытие - вложенными контурами: чем дальше от плитки, тем меньше слоёв накрывают точку.
        $alpha = [int][math]::Max(1, [math]::Round(255 * 0.28 / $shadow))
        $ink = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb($alpha, 0, 0, 0))
        for ($i = $shadow; $i -ge 1; $i--) {
            $s = New-VpnRoundedRect ($x - $i) ($y - $i + $drop * $i / $shadow) ($plate + 2 * $i) ($plate + 2 * $i) ($radius + $i)
            $g.FillPath($ink, $s); $s.Dispose()
        }
        $ink.Dispose()
    }
    $shape = New-VpnRoundedRect $x $y $plate $plate $radius
    $rgb = $script:VpnTileColor[$Kind]
    $fill = if ($Kind -eq 'vpn') { $Accent } else { [System.Drawing.Color]::FromArgb($rgb[0], $rgb[1], $rgb[2]) }
    $brush = New-Object System.Drawing.SolidBrush $fill
    $g.FillPath($brush, $shape)
    $brush.Dispose()
    if ($plate -ge 24) {
        # Светлая линия по верхнему краю, 20 % белого.
        $g.SetClip($shape)
        $line = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(51, 255, 255, 255))
        $g.FillRectangle($line, $x, $y, $plate, [math]::Max(1.0, $plate / 48.0))
        $line.Dispose(); $g.ResetClip()
    }
    $em = 25 * $plate / 48.0
    $glyph = New-VpnGlyphPath $script:VpnGlyph[$Kind] $em ($x + ($plate - $em) / 2) ($y + ($plate - $em) / 2)
    $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
    $g.FillPath($white, $glyph)
    $white.Dispose(); $glyph.Dispose(); $shape.Dispose()
    $g.Dispose()
    $bmp
}

function New-TrayGlyph {
    # Значок трея: глиф «VPN» одним цветом, без плашки; состояние показывает цвет (как в макете).
    # Kind: on | off | warn | alarm. «Включено» - акцент системы, «выключено» - цвет текста
    # панели задач на 62 %, замечание и авария - жёлтый и красный по теме панели.
    param([string]$Kind, [int]$Size, [bool]$LightTaskbar, $Accent)
    if ($LightTaskbar) { $on = $Accent.Dark1; $ink = [System.Drawing.Color]::FromArgb(26, 26, 26)
                         $warn = [System.Drawing.Color]::FromArgb(157, 93, 0);   $bad = [System.Drawing.Color]::FromArgb(196, 43, 28) }
    else               { $on = $Accent.Light2; $ink = [System.Drawing.Color]::White
                         $warn = [System.Drawing.Color]::FromArgb(252, 225, 0);  $bad = [System.Drawing.Color]::FromArgb(255, 153, 164) }
    $color = $on
    if ($Kind -eq 'off') { $color = [System.Drawing.Color]::FromArgb(158, $ink.R, $ink.G, $ink.B) }
    elseif ($Kind -eq 'warn') { $color = $warn } elseif ($Kind -eq 'alarm') { $color = $bad }
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $glyph = New-VpnGlyphPath $script:VpnGlyph['vpn'] $Size 0 0
    $brush = New-Object System.Drawing.SolidBrush $color
    $g.FillPath($brush, $glyph)
    $brush.Dispose(); $glyph.Dispose()
    $g.Dispose()
    $bmp
}

function Save-IconFile {
    # Несколько размеров (16..256) в одном .ico, несжатые 32-битные DIB - формат понимает весь Windows.
    param([string]$Kind, [string]$Path, [System.Drawing.Color]$Accent = [System.Drawing.Color]::Empty)
    $sizes = 16, 20, 24, 32, 40, 48, 64, 128, 256
    $blobs = @()
    foreach ($s in $sizes) {
        $bmp = New-IconTile $Kind $s $Accent
        $rect = New-Object System.Drawing.Rectangle 0, 0, $s, $s
        $d = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $stride = $d.Stride
        $px = New-Object byte[] ($stride * $s)
        [System.Runtime.InteropServices.Marshal]::Copy($d.Scan0, $px, 0, $px.Length)
        $bmp.UnlockBits($d); $bmp.Dispose()
        # GDI+ хранит строки сверху вниз, ICO нужно снизу вверх
        $xor = New-Object byte[] ($s * $s * 4)
        for ($y = 0; $y -lt $s; $y++) { [Array]::Copy($px, $y * $stride, $xor, ($s - 1 - $y) * $s * 4, $s * 4) }
        $mask = New-Object byte[] ([int]([math]::Ceiling($s / 32.0) * 4) * $s)
        $ms = New-Object System.IO.MemoryStream
        $w = New-Object System.IO.BinaryWriter($ms)
        $w.Write([uint32]40); $w.Write([int32]$s); $w.Write([int32]($s * 2)); $w.Write([uint16]1); $w.Write([uint16]32)
        $w.Write([uint32]0); $w.Write([uint32]($xor.Length + $mask.Length)); $w.Write([int32]0); $w.Write([int32]0)
        $w.Write([uint32]0); $w.Write([uint32]0)
        $w.Write($xor); $w.Write($mask); $w.Flush()
        $blobs += ,($ms.ToArray())
        $w.Dispose(); $ms.Dispose()
    }
    $out = New-Object System.IO.MemoryStream
    $ow = New-Object System.IO.BinaryWriter($out)
    $ow.Write([uint16]0); $ow.Write([uint16]1); $ow.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $dim = $sizes[$i]; if ($dim -ge 256) { $dim = 0 }
        $ow.Write([byte]$dim); $ow.Write([byte]$dim); $ow.Write([byte]0); $ow.Write([byte]0)
        $ow.Write([uint16]1); $ow.Write([uint16]32); $ow.Write([uint32]$blobs[$i].Length); $ow.Write([uint32]$offset)
        $offset += $blobs[$i].Length
    }
    foreach ($b in $blobs) { $ow.Write($b) }
    $ow.Flush()
    [System.IO.File]::WriteAllBytes($Path, $out.ToArray())
    $ow.Dispose(); $out.Dispose()
}

function Register-VpnToastIdentity {
    # Личность отправителя уведомлений для текущего пользователя (обычные права).
    # Без неё Windows молча отбрасывает уведомления; трей в этом случае показывает всплывашку.
    New-Item -Path $script:VpnIconDir -ItemType Directory -Force | Out-Null
    $accent = Get-VpnAccent
    $bmp = New-IconTile 'vpn' 256 $accent.Accent
    $bmp.Save($script:VpnToastIcon, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    New-Item -Path $script:VpnToastIdKey -Force | Out-Null
    Set-ItemProperty $script:VpnToastIdKey -Name DisplayName -Value $script:VpnToastName
    Set-ItemProperty $script:VpnToastIdKey -Name IconUri -Value $script:VpnToastIcon
}
