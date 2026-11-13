# 用环境变量里的 DeepSeek Key 构建一个本地测试包。
#
# 用法（PowerShell）：
#   $env:DEEPSEEK_API_KEY = "sk-..."
#   ./tool/build_deepseek.ps1
#
# 注意：--dart-define 的值会进入 APK，可被反编译提取。
# 这个包只用于本机演示，不要公开分发；演示结束请到服务商控制台撤销 Key。
param(
    [string]$Output = "dist/TimeAnchor-v1.0.0-deepseek.apk"
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($env:DEEPSEEK_API_KEY)) {
    throw "请先设置环境变量 DEEPSEEK_API_KEY，例如：`$env:DEEPSEEK_API_KEY = 'sk-...'"
}

Push-Location (Join-Path $PSScriptRoot "..")
try {
    flutter build apk --release --no-tree-shake-icons `
        --dart-define=DEEPSEEK_API_KEY=$env:DEEPSEEK_API_KEY `
        --dart-define=LLM_PROVIDER=deepseek `
        --dart-define=LLM_MODEL=deepseek-chat
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build apk 失败（exit $LASTEXITCODE）"
    }

    $built = "build/app/outputs/flutter-apk/app-release.apk"
    if (-not (Test-Path $built)) {
        throw "未找到构建产物：$built"
    }
    $outDir = Split-Path -Parent $Output
    if ($outDir -and -not (Test-Path $outDir)) {
        New-Item -ItemType Directory -Path $outDir | Out-Null
    }
    Copy-Item -LiteralPath $built -Destination $Output -Force
    Write-Host "已生成：$Output"
    Write-Host "提醒：该包内含可提取的 API Key，仅限本机演示。"
}
finally {
    Pop-Location
}
