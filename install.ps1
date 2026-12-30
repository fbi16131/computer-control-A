param(
    [string]$TargetDir = (Join-Path $env:USERPROFILE ".gemini\config\plugins\deepseek-cua"),
    [ValidateSet("allow", "elicit")]
    [string]$ConsentMode = "allow"
)

$ErrorActionPreference = "Stop"
$SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path

Write-Host "==> Installing Antigravity DeepSeek CUA plugin to: $TargetDir" -ForegroundColor Cyan

# Check prerequisites
foreach ($cmd in @("node", "pnpm")) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        throw "Required command '$cmd' not found on PATH. Please install Node.js and pnpm first."
    }
}

# Create directory layout
$dirs = @(
    $TargetDir,
    (Join-Path $TargetDir "assets"),
    (Join-Path $TargetDir "rules"),
    (Join-Path $TargetDir "skills\deepseek-cua"),
    (Join-Path $TargetDir "runtime"),
    (Join-Path $TargetDir "preview\ui"),
    (Join-Path $TargetDir "dsh-home\profiles\cua-mcp")
)
foreach ($d in $dirs) {
    New-Item -ItemType Directory -Force -Path $d | Out-Null
}

# Copy plugin files
Copy-Item -Force (Join-Path $SourceDir "plugin.json") (Join-Path $TargetDir "plugin.json")
Copy-Item -Force (Join-Path $SourceDir "README.md") (Join-Path $TargetDir "README.md")
Copy-Item -Force (Join-Path $SourceDir "LICENSE") (Join-Path $TargetDir "LICENSE")
Copy-Item -Force (Join-Path $SourceDir "THIRD_PARTY_NOTICES.md") (Join-Path $TargetDir "THIRD_PARTY_NOTICES.md")
Copy-Item -Force (Join-Path $SourceDir "assets\logo.svg") (Join-Path $TargetDir "assets\logo.svg")
Copy-Item -Force (Join-Path $SourceDir "rules\AGENTS.md") (Join-Path $TargetDir "rules\AGENTS.md")
Copy-Item -Force (Join-Path $SourceDir "skills\deepseek-cua\SKILL.md") (Join-Path $TargetDir "skills\deepseek-cua\SKILL.md")
Copy-Item -Force (Join-Path $SourceDir "runtime\package.json") (Join-Path $TargetDir "runtime\package.json")
Copy-Item -Force (Join-Path $SourceDir "runtime\.npmrc") (Join-Path $TargetDir "runtime\.npmrc")
Copy-Item -Force (Join-Path $SourceDir "runtime\boot-cua-mcp.mjs") (Join-Path $TargetDir "runtime\boot-cua-mcp.mjs")
Copy-Item -Force (Join-Path $SourceDir "preview\package.json") (Join-Path $TargetDir "preview\package.json")
Copy-Item -Force (Join-Path $SourceDir "preview\.npmrc") (Join-Path $TargetDir "preview\.npmrc")
Copy-Item -Force (Join-Path $SourceDir "preview\build.mjs") (Join-Path $TargetDir "preview\build.mjs")
Copy-Item -Force (Join-Path $SourceDir "preview\capture-worker.ps1") (Join-Path $TargetDir "preview\capture-worker.ps1")
Copy-Item -Force (Join-Path $SourceDir "preview\floating-pip.ps1") (Join-Path $TargetDir "preview\floating-pip.ps1")
Copy-Item -Force (Join-Path $SourceDir "preview\window-overlay.ps1") (Join-Path $TargetDir "preview\window-overlay.ps1")
Copy-Item -Force (Join-Path $SourceDir "preview\server.mjs") (Join-Path $TargetDir "preview\server.mjs")
Copy-Item -Force (Join-Path $SourceDir "preview\ui\app.ts") (Join-Path $TargetDir "preview\ui\app.ts")

# Write mouse-non-conflict cordis.patch.yml if not already customized
$patchDest = Join-Path $TargetDir "dsh-home\profiles\cua-mcp\cordis.patch.yml"
if (-not (Test-Path $patchDest)) {
    Copy-Item -Force (Join-Path $SourceDir "dsh-home-template\profiles\cua-mcp\cordis.patch.yml") $patchDest
}

# Install isolated @deepseek-ai/dsh runtime
Write-Host "==> Installing isolated @deepseek-ai/dsh runtime..." -ForegroundColor Cyan
pnpm install --dir (Join-Path $TargetDir "runtime")
if ($LASTEXITCODE -ne 0) { throw "Failed to install runtime dependencies." }

# Install & build CUA Virtual Screen preview MCP App
Write-Host "==> Installing and building CUA Virtual Screen MCP App..." -ForegroundColor Cyan
pnpm install --dir (Join-Path $TargetDir "preview")
if ($LASTEXITCODE -ne 0) { throw "Failed to install preview dependencies." }
node (Join-Path $TargetDir "preview\build.mjs")
if ($LASTEXITCODE -ne 0) { throw "Failed to build preview UI." }

# Generate local mcp_config.json with absolute paths
$bootScript = Join-Path $TargetDir "runtime\boot-cua-mcp.mjs"
$dshHome = Join-Path $TargetDir "dsh-home"
$previewServer = Join-Path $TargetDir "preview\server.mjs"

$mcpConfig = [ordered]@{
    mcpServers = [ordered]@{
        "cua-mcp" = [ordered]@{
            command = "node"
            args    = @($bootScript)
            env     = [ordered]@{
                DSH_HOME        = $dshHome
                DSH_CUA_CONSENT = $ConsentMode
            }
        }
        "cua-preview" = [ordered]@{
            command = "node"
            args    = @($previewServer)
        }
    }
}
$mcpJson = $mcpConfig | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText((Join-Path $TargetDir "mcp_config.json"), $mcpJson + "`n", [System.Text.UTF8Encoding]::new($false))

Write-Host ""
Write-Host "Installation complete!" -ForegroundColor Green
Write-Host "Plugin path: $TargetDir"
Write-Host "Restart or refresh Antigravity if the plugin or 'CUA 虚拟屏' pane does not appear immediately."
