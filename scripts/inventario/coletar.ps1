# Inventário rápido: grava o computador e os monitores desta máquina em
# coletas\NOME-DA-MAQUINA.csv, ao lado deste arquivo. Rodar várias vezes na mesma
# máquina não duplica: o arquivo dela é substituído.
$ErrorActionPreference = 'SilentlyContinue'
$pasta  = Split-Path -Parent $MyInvocation.MyCommand.Path
$coletas = Join-Path $pasta 'coletas'
$csv    = Join-Path $coletas "$env:COMPUTERNAME.csv"
$texto  = { param($a) if ($a) { -join ($a | Where-Object { $_ -ne 0 } | ForEach-Object { [char]$_ }) } }

$cs   = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$cpu  = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$ram  = [math]::Round($cs.TotalPhysicalMemory / 1GB)
$chassi = (Get-CimInstance Win32_SystemEnclosure).ChassisTypes
$tipoPc = if ($chassi | Where-Object { $_ -in 8,9,10,14,30,31,32 }) { 'Notebook' } else { 'Desktop' }

$agora = Get-Date -Format 'yyyy-MM-dd HH:mm'
$linhas = @([pscustomobject]@{
  Maquina = $env:COMPUTERNAME; Usuario = $env:USERNAME; Tipo = $tipoPc
  Modelo = "$($cs.Manufacturer) $($cs.Model)".Trim(); NumeroSerie = $bios.SerialNumber
  Detalhes = "$cpu · $ram GB RAM"; ColetadoEm = $agora
})
Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID | ForEach-Object {
  $modelo = & $texto $_.UserFriendlyName
  if ($modelo) {   # sem modelo = tela do próprio notebook
    $linhas += [pscustomobject]@{
      Maquina = $env:COMPUTERNAME; Usuario = $env:USERNAME; Tipo = 'Monitor'
      Modelo = $modelo; NumeroSerie = & $texto $_.SerialNumberID
      Detalhes = "Fabricado em $($_.YearOfManufacture)"; ColetadoEm = $agora
    }
  }
}

# Um arquivo por máquina: nenhuma disputa com outra coleta nem com o Excel aberto.
try {
  New-Item -ItemType Directory -Force -Path $coletas -ErrorAction Stop | Out-Null
  $linhas | Export-Csv $csv -Delimiter ';' -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
} catch {
  Write-Host ''
  Write-Host "NÃO GRAVOU: $($_.Exception.Message)" -ForegroundColor Red
  Write-Host 'Feche o arquivo no Excel ou rode a partir de uma pasta em que você possa gravar.'
  exit 1
}

Write-Host ''
Write-Host "Pronto! $($linhas.Count) equipamento(s) gravados em $csv" -ForegroundColor Green
$linhas | Format-Table Tipo, Modelo, NumeroSerie -AutoSize | Out-String | Write-Host
