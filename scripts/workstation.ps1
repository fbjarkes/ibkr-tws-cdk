param(
  [Parameter(Mandatory)][ValidateSet('start','stop','status','down')][string]$Action,
  [string]$Profile = 'poweruser',
  [string]$Region = '',
  [switch]$SkipDeployCheck
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
if (-not $Region) {
  $settings = Get-Content -Raw (Join-Path $projectRoot 'config/workstation.json') | ConvertFrom-Json
  $Region = $settings.region
  $localFile = Join-Path $projectRoot 'config/local.json'
  if (Test-Path $localFile) {
    $localSettings = Get-Content -Raw $localFile | ConvertFrom-Json
    if ($localSettings.region) { $Region = $localSettings.region }
  }
}
function Invoke-Aws {
  param([string[]]$CliArgs)
  $result = & aws @CliArgs --profile $Profile --region $Region
  if ($LASTEXITCODE -ne 0) { throw "AWS CLI failed: $($CliArgs[0..1] -join ' ')" }
  return $result
}
# Warn when the local code differs from the deployed TwsDesktop stack; a plain
# start boots the last deployed configuration. Never blocks the lifecycle action.
function Test-DeployState {
  if ($SkipDeployCheck) { return }
  Write-Host 'Checking for undeployed changes (cdk diff, usually 20-60 s)...' -ForegroundColor Cyan
  $npx = if ($IsWindows -or $env:OS -eq 'Windows_NT') { 'npx.cmd' } else { 'npx' }
  $timer = [Diagnostics.Stopwatch]::StartNew()
  Push-Location $projectRoot
  # cdk writes the diff to stderr; keep stderr from becoming a terminating error.
  $previousPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { $output = & $npx cdk diff TwsDesktop --profile $Profile --fail 2>&1 | ForEach-Object { "$_" }; $exitCode = $LASTEXITCODE }
  finally { $ErrorActionPreference = $previousPreference; Pop-Location }
  $seconds = [math]::Round($timer.Elapsed.TotalSeconds)
  $summary = $output | Select-String -Pattern 'Number of stacks with differences:\s*(\d+)' | Select-Object -Last 1
  if ($exitCode -eq 0 -or ($summary -and $summary.Matches[0].Groups[1].Value -eq '0')) {
    Write-Host "Deployed stack matches local code (checked in $seconds s)." -ForegroundColor Green
  } elseif ($summary) {
    # Resource-level lines only; run cdk diff yourself for the full diff.
    $output | Where-Object { $_ -match '^Stack |^\[[-+~]\] ' } | Write-Host
    Write-Host "DEPLOY NEEDED: local code differs from the deployed TwsDesktop stack (checked in $seconds s)." -ForegroundColor Yellow
    Write-Host "Save work, then run: npx cdk deploy TwsDesktop --profile $Profile --require-approval never" -ForegroundColor Yellow
  } else {
    Write-Host "Could not check deploy state (cdk diff exit code $exitCode after $seconds s):" -ForegroundColor Yellow
    $output | Select-Object -Last 10 | Write-Host
  }
  # The check is advisory: don't let cdk diff's exit code become the script's.
  $global:LASTEXITCODE = 0
}
$instance = Invoke-Aws -CliArgs @('cloudformation','describe-stacks','--stack-name','TwsDesktop','--query',"Stacks[0].Outputs[?OutputKey=='InstanceId'].OutputValue | [0]",'--output','text')
if ($instance -notmatch '^i-[a-f0-9]+$') { throw 'Could not resolve desktop instance ID' }
switch ($Action) {
  'status' {
    Invoke-Aws -CliArgs @('ec2','describe-instances','--instance-ids',$instance,'--query','Reservations[0].Instances[0].{Id:InstanceId,State:State.Name,Type:InstanceType,PublicIp:PublicIpAddress}','--output','table') | Out-Host
    Test-DeployState
  }
  'start' {
    Invoke-Aws -CliArgs @('ec2','start-instances','--instance-ids',$instance) | Out-Null
    # Check while the instance boots, so the check adds no waiting time.
    Test-DeployState
    Write-Host 'Waiting for EC2 status checks...' -ForegroundColor Cyan
    Invoke-Aws -CliArgs @('ec2','wait','instance-status-ok','--instance-ids',$instance)
    Write-Host 'EC2 checks passed. Use the status command to obtain the current public IPv4 for RDP; desktop services may need a little longer to start.'
  }
  { $_ -in 'stop','down' } {
    $state = Invoke-Aws -CliArgs @('ec2','describe-instances','--instance-ids',$instance,'--query','Reservations[0].Instances[0].State.Name','--output','text')
    if ($state -eq 'running') {
      # Normal EC2 OS shutdown: application/SSH checks must not block stopping.
      Invoke-Aws -CliArgs @('ec2','stop-instances','--instance-ids',$instance,'--no-force','--no-skip-os-shutdown') | Out-Null
    } elseif ($state -notin @('stopped','stopping')) {
      throw "Wait for a stable instance state; current state: $state"
    }
    if ($state -ne 'stopped') {
      Invoke-Aws -CliArgs @('ec2','wait','instance-stopped','--instance-ids',$instance)
    }
    if ($Action -eq 'down') {
      Write-Host ""
      Write-Host "WARNING: This will destroy the TwsDesktop stack and cannot be undone." -ForegroundColor Red
      Write-Host "The data disk (/srv/tws/home) will be retained, but the EC2 instance and root disk will be deleted." -ForegroundColor Yellow
      Write-Host ""
      $confirmation = Read-Host "Type 'y' to confirm destruction, or press Enter to cancel"
      if ($confirmation -ne 'y') {
        Write-Host "Cancelled."
        exit 0
      }
      Push-Location $projectRoot
      $npx = if ($IsWindows) { 'npx.cmd' } else { 'npx' }
      try { & $npx cdk destroy TwsDesktop --profile $Profile; if ($LASTEXITCODE -ne 0) { throw 'CDK destroy failed' } }
      finally { Pop-Location }
    }
  }
}
