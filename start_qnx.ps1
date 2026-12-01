$ErrorActionPreference = "Stop"
Set-Location -Path $PSScriptRoot

Write-Host "[qprobe] Cleaning up any lingering qemu-system-x86_64 processes..." -ForegroundColor Cyan
Get-Process -Name "qemu-system-x86_64" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300

$qemuExe = "C:\Program Files\qemu\qemu-system-x86_64.exe"
if (-not (Test-Path $qemuExe)) {
    Write-Error "QEMU executable not found at: $qemuExe"
    exit 1
}

$qemuArgs = @(
    "-smp", "2",
    "-cpu", "max",
    "-m", "1G",
    "-kernel", "C:\qnx_vm\output\ifs.bin",
    "-drive", "file=C:\qnx_vm\output\disk-qemu,format=raw,if=ide,id=drv0",
    "-netdev", "user,id=net0,hostfwd=tcp::2222-:22",
    "-device", "virtio-net-pci,netdev=net0,mac=52:54:00:93:a0:d3,csum=off,gso=off",
    "-nographic"
)

$qemuOptionsFile = "C:\qnx_vm\output\build\qemu_options"
if (Test-Path $qemuOptionsFile) {
    $extraRaw = Get-Content -Path $qemuOptionsFile -Raw
    if (-not [string]::IsNullOrWhiteSpace($extraRaw)) {
        $extraTokens = $extraRaw -split "\s+" | Where-Object { $_ -ne "" }
        $qemuArgs += $extraTokens
    }
}

Write-Host "[qprobe] Booting QNX SDP 8.0 QEMU VM in background..." -ForegroundColor Cyan
$qemuProc = Start-Process -FilePath $qemuExe -ArgumentList $qemuArgs -WindowStyle Hidden -PassThru

try {
    Write-Host "[qprobe] Waiting for QNX guest sshd banner on 127.0.0.1:2222 (up to 60s)..." -ForegroundColor Yellow
    $sshReady = $false
    $deadline = (Get-Date).AddSeconds(60)

    while ((Get-Date) -lt $deadline) {
        if ($qemuProc.HasExited) {
            throw "QEMU exited prematurely with code $($qemuProc.ExitCode)."
        }

        $client = $null
        try {
            $client = New-Object System.Net.Sockets.TcpClient
            $async = $client.BeginConnect("127.0.0.1", 2222, $null, $null)
            if ($async.AsyncWaitHandle.WaitOne(1000, $false) -and $client.Connected) {
                $client.EndConnect($async)
                $stream = $client.GetStream()
                $stream.ReadTimeout = 1000
                $buffer = New-Object byte[] 64
                $bytesRead = $stream.Read($buffer, 0, $buffer.Length)
                if ($bytesRead -gt 0) {
                    $banner = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $bytesRead)
                    if ($banner.StartsWith("SSH-")) {
                        Write-Host "[qprobe] QNX sshd ready: $($banner.Trim())" -ForegroundColor Green
                        $sshReady = $true
                        break
                    }
                }
            }
        }
        catch {
            # Guest sshd not ready yet; keep polling
        }
        finally {
            if ($null -ne $client) {
                $client.Close()
                $client.Dispose()
            }
        }

        Start-Sleep -Seconds 1
    }

    if (-not $sshReady) {
        throw "Timed out after 60 seconds waiting for QNX sshd banner on 127.0.0.1:2222."
    }

    $venvActivate = Join-Path $PSScriptRoot ".venv\Scripts\Activate.ps1"
    if (Test-Path $venvActivate) {
        & $venvActivate
    }

    Write-Host "[qprobe] Launching qnx_inspector.py..." -ForegroundColor Cyan
    python qnx_inspector.py --host localhost --port 2222
}
finally {
    Write-Host "[qprobe] Shutting down background QEMU VM (PID $($qemuProc.Id))..." -ForegroundColor Cyan
    if ($null -ne $qemuProc -and -not $qemuProc.HasExited) {
        Stop-Process -Id $qemuProc.Id -Force -ErrorAction SilentlyContinue
    }
}
