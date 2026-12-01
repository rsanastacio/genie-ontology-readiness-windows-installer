<#
Instala ou atualiza o Genie Ontology Readiness (databricks-solutions/genie-ontology-readiness).
Compatível com Windows PowerShell 5.1: não usa '&&'.

Modo Git (padrão): o runtime do Apps baixa o repo e faz o build. Não precisa de Node, npm nem Python.
Modo Local: build do frontend com npm + bundle deploy + scripts/post_deploy.py (caminho "Advanced" do README).
  Rode da raiz do repo upstream ou de qualquer pasta: sem databricks.yml, o script baixa o zip da tag.

Exemplos:
  powershell -ExecutionPolicy Bypass -File .\install-gor.ps1 -Profile meu-perfil -WarehouseId abc123 -Catalogs cat_a,cat_b -ApplyGrants
  powershell -ExecutionPolicy Bypass -File .\install-gor.ps1 -Mode Local -Profile meu-perfil -WarehouseId abc123
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [Alias("Profile")] [string] $DbProfile,
    [Parameter(Mandatory = $true)] [string] $WarehouseId,
    [ValidateSet('Git', 'Local')] [string] $Mode = 'Git',
    [string] $AppName = 'genie-ontology-readiness',
    [string] $GitTag = 'v1.5.1',
    [string[]] $Catalogs = @(),
    [switch] $ApplyGrants,
    [switch] $UseLakebase
)

$ErrorActionPreference = 'Stop'
$RepoUrl = 'https://github.com/databricks-solutions/genie-ontology-readiness.git'

function Write-Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

# PS 5.1 transforma stderr de executável nativo em exceção quando EAP=Stop; checar $LASTEXITCODE.
function Invoke-Native {
    param([string] $Exe, [string[]] $ArgList, [switch] $AllowFail, [switch] $Stream)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($Stream) { & $Exe @ArgList | Out-Host; $out = @() } else { $out = & $Exe @ArgList }
    } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0 -and -not $AllowFail) {
        throw "Falhou ($LASTEXITCODE): $Exe $($ArgList -join ' ')"
    }
    return ($out -join "`n")
}

function Invoke-Db([string[]] $ArgList, [switch] $AllowFail, [switch] $Stream) {
    Invoke-Native -Exe 'databricks' -ArgList ($ArgList + @('--profile', $DbProfile)) -AllowFail:$AllowFail -Stream:$Stream
}

# PS 5.1 grava UTF-8 com BOM no Set-Content; a CLI não aceita BOM no --json @arquivo.
function Write-JsonFile($obj) {
    $path = Join-Path $env:TEMP ("gor-" + [guid]::NewGuid().ToString() + '.json')
    $json = $obj | ConvertTo-Json -Depth 10
    [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($false)))
    return $path
}

function Require-Command($name, $hint) {
    if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { throw "Comando '$name' não encontrado. $hint" }
}

function Get-App {
    $raw = Invoke-Db @('apps', 'get', $AppName, '--output', 'json') -AllowFail
    if ($LASTEXITCODE -ne 0) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Wait-AppRunning {
    $deadline = (Get-Date).AddMinutes(10)
    while ((Get-Date) -lt $deadline) {
        $app = Get-App
        $state = $app.app_status.state
        Write-Host "  app_status: $state"
        if ($state -eq 'RUNNING') { return $app }
        if ($state -in @('CRASHED', 'UNAVAILABLE')) {
            throw "App não subiu ($state): $($app.app_status.message). Veja os logs em Apps > $AppName > Logs."
        }
        Start-Sleep -Seconds 15
    }
    throw 'Timeout esperando o app ficar RUNNING.'
}

function Invoke-Sql([string] $statement) {
    $body = Write-JsonFile @{ warehouse_id = $WarehouseId; statement = $statement; wait_timeout = '30s'; on_wait_timeout = 'CONTINUE' }
    $res = Invoke-Db @('api', 'post', '/api/2.0/sql/statements', '--json', "@$body") | ConvertFrom-Json
    Remove-Item $body -ErrorAction SilentlyContinue
    while ($res.status.state -in @('PENDING', 'RUNNING')) {
        Start-Sleep -Seconds 3
        $res = Invoke-Db @('api', 'get', "/api/2.0/sql/statements/$($res.statement_id)") | ConvertFrom-Json
    }
    if ($res.status.state -ne 'SUCCEEDED') { throw "SQL falhou [$statement]: $($res.status.error.message)" }
}

function Get-GrantStatements([string] $sp) {
    $p = "``$sp``"
    $sql = @(
        "GRANT USE CATALOG ON CATALOG system TO $p",
        "GRANT USE SCHEMA ON SCHEMA system.information_schema TO $p",
        "GRANT SELECT ON SCHEMA system.information_schema TO $p",
        "GRANT USE SCHEMA ON SCHEMA system.access TO $p",
        "GRANT SELECT ON SCHEMA system.access TO $p",
        "GRANT USE SCHEMA ON SCHEMA system.query TO $p",
        "GRANT SELECT ON SCHEMA system.query TO $p"
    )
    foreach ($c in $Catalogs) {
        $sql += "GRANT USE CATALOG ON CATALOG ``$c`` TO $p"
        $sql += "GRANT USE SCHEMA ON CATALOG ``$c`` TO $p"
        $sql += "GRANT SELECT ON CATALOG ``$c`` TO $p"
    }
    return $sql
}

# ---------------------------------------------------------------------------
Write-Step 'Pré-requisitos'
Require-Command 'databricks' 'Instale a Databricks CLI: https://docs.databricks.com/aws/en/dev-tools/cli/install'
Write-Host (Invoke-Native 'databricks' @('--version'))
$me = Invoke-Db @('current-user', 'me', '--output', 'json') | ConvertFrom-Json
Write-Host "  Usuário: $($me.userName)"
$null = Invoke-Db @('warehouses', 'get', $WarehouseId, '--output', 'json')
Write-Host "  Warehouse $WarehouseId OK"

if ($Mode -eq 'Git') {
    Write-Step "Criar app '$AppName' (se não existir)"
    $app = Get-App
    if ($null -eq $app) {
        $spec = Write-JsonFile @{
            name             = $AppName
            description      = 'Genie Ontology Readiness - assess, learn, and plan'
            user_api_scopes  = @('sql')
            resources        = @(@{ name = 'sql-warehouse'; sql_warehouse = @{ id = $WarehouseId; permission = 'CAN_USE' } })
            git_repository   = @{ url = $RepoUrl; provider = 'gitHub' }
        }
        Invoke-Db @('apps', 'create', '--json', "@$spec") -Stream
        Remove-Item $spec -ErrorAction SilentlyContinue
        $app = Get-App
    } else {
        Write-Host '  App já existe: só atualiza o código.'
    }

    if ($app.compute_status.state -ne 'ACTIVE') {
        Write-Step 'Iniciar compute do app'
        Invoke-Db @('apps', 'start', $AppName) -Stream
    }

    Write-Step "Deploy from Git (tag $GitTag, path app)"
    # O build do frontend roda no runtime do Apps; o workspace precisa alcançar github.com.
    Invoke-Db @('apps', 'deploy', $AppName, '--git-tag', $GitTag, '--git-source-code-path', 'app') -Stream
    $app = Wait-AppRunning

    Write-Step 'Grants do service principal'
    $sp = $app.service_principal_client_id
    Write-Host "  SP (client id): $sp"
    $grants = Get-GrantStatements $sp
    $grantFile = Join-Path (Get-Location) "grants-$AppName.sql"
    [IO.File]::WriteAllText($grantFile, (($grants | ForEach-Object { "$_;" }) -join "`r`n"), (New-Object Text.UTF8Encoding($false)))
    Write-Host "  SQL salvo em $grantFile"
    if ($ApplyGrants) {
        foreach ($g in $grants) { Write-Host "  $g"; Invoke-Sql $g }
    } else {
        Write-Host '  Rode esse SQL como quem tem GRANT em system.* e nos catálogos (ou use -ApplyGrants).'
    }
    if ($UseLakebase) {
        Write-Host '  -UseLakebase não se aplica ao modo Git: adicione o recurso lakebase-db pela UI (README, passo 1 e 3).' -ForegroundColor Yellow
    }
}
else {
    Write-Step 'Pré-requisitos do modo Local'
    if (-not (Test-Path '.\databricks.yml') -or -not (Test-Path '.\app\frontend\package.json')) {
        $src = Join-Path $PSScriptRoot "genie-ontology-readiness-$($GitTag.TrimStart('v'))"
        if (-not (Test-Path (Join-Path $src 'databricks.yml'))) {
            Write-Host "  Baixando o código da tag $GitTag"
            $zip = Join-Path $env:TEMP "gor-$GitTag.zip"
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/databricks-solutions/genie-ontology-readiness/archive/refs/tags/$GitTag.zip" -OutFile $zip
            Expand-Archive -Path $zip -DestinationPath $PSScriptRoot -Force
        }
        Set-Location $src
        Write-Host "  Usando $src"
    }
    Require-Command 'npm' 'Instale o Node.js LTS: https://nodejs.org'
    $py = if (Get-Command python -ErrorAction SilentlyContinue) { 'python' } elseif (Get-Command py -ErrorAction SilentlyContinue) { 'py' } else { $null }
    if (-not $py) { throw 'Python 3.9+ não encontrado (python ou py).' }
    Write-Host "  npm registry: $(Invoke-Native 'npm' @('config', 'get', 'registry'))"

    Write-Step 'Build do frontend'
    Push-Location '.\app\frontend'
    try {
        Invoke-Native 'npm' @('install', '--no-audit', '--no-fund') -Stream
        Invoke-Native 'npm' @('run', 'build') -Stream
    } finally { Pop-Location }
    if (-not (Test-Path '.\app\frontend\dist\index.html')) { throw 'Build não gerou app\frontend\dist\index.html.' }

    Write-Step 'bundle deploy (cria o app e o recurso do warehouse)'
    if ($null -eq (Get-App)) {
        Invoke-Db @('bundle', 'deploy', '-t', 'prod', "--var=warehouse_id=$WarehouseId") -Stream
    } else {
        Write-Host '  App já existe: pula bundle deploy (upgrade só com post_deploy.py).'
    }

    Write-Step 'post_deploy.py (grants, histórico, deploy do código)'
    $env:DATABRICKS_PROFILE = $DbProfile
    $env:TARGET = 'prod'
    $env:WAREHOUSE_ID = $WarehouseId
    if ($Catalogs.Count -gt 0) { $env:ASSESS_CATALOGS = ($Catalogs -join ',') }
    if ($UseLakebase) { $env:USE_LAKEBASE = 'true' }
    Invoke-Native $py @('scripts\post_deploy.py') -Stream
    $app = Wait-AppRunning
}

Write-Step 'Concluído'
Write-Host "  URL: $($app.url)"
Write-Host '  Opcional: MANAGE DISCOVER para o SP (account admin, pela UI do Discover) para pontuar o pilar Domains.'
