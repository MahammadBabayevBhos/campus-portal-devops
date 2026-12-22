<#
.SYNOPSIS
  Creates the three lab VMs (k8s-master, k8s-worker1, k8s-worker2) in VMware Workstation
  from the Ubuntu 24.04 cloud image. Each VM gets a cloud-init seed ISO with a static IP,
  hostname and the control node's SSH key. Everything else is done by Ansible.

.EXAMPLE
  .\create-vms.ps1 -Start
#>
param(
    [string]$VmRoot        = 'D:\VMs\campus',
    [string]$BaseVmdk      = 'D:\VMs\images\noble-server-cloudimg-amd64.vmdk',
    [string]$DiskSize      = '25GB',
    [string]$PublicKeyFile = '',
    [string]$WslDistro     = 'control-node',
    [switch]$Start
)

$ErrorActionPreference = 'Stop'

$vmwareDir = 'C:\Program Files (x86)\VMware\VMware Workstation'
$vdisk     = Join-Path $vmwareDir 'vmware-vdiskmanager.exe'
$vmrun     = Join-Path $vmwareDir 'vmrun.exe'
$tplDir    = Join-Path $PSScriptRoot 'cloud-init'
$gateway   = '192.168.111.2'

# MAC addresses are fixed so netplan can match them; 00:50:56:00-3F is VMware's static range.
$nodes = @(
    @{ Name = 'k8s-master';  Ip = '192.168.111.10'; Mac = '00:50:56:2a:00:10'; MemMB = 4096; Cpu = 2 },   # 3 GB until 23 Dec, see docs/release-night.md §7
    @{ Name = 'k8s-worker1'; Ip = '192.168.111.11'; Mac = '00:50:56:2a:00:11'; MemMB = 1536; Cpu = 2 },
    @{ Name = 'k8s-worker2'; Ip = '192.168.111.12'; Mac = '00:50:56:2a:00:12'; MemMB = 2048; Cpu = 2 }
)

function ConvertTo-WslPath([string]$p) {
    $drive = $p.Substring(0, 1).ToLower()
    '/mnt/' + $drive + ($p.Substring(2) -replace '\\', '/')
}

function Write-Lf([string]$path, [string]$text) {
    # cloud-init and vmx files must be UTF-8 without BOM and with LF endings
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($path, ($text -replace "`r`n", "`n"), $utf8)
}

if (-not (Test-Path $BaseVmdk)) { throw "Base image not found: $BaseVmdk" }

if ($PublicKeyFile) {
    $pubKey = (Get-Content $PublicKeyFile -Raw).Trim()
} else {
    $pubKey = (wsl -d $WslDistro -u devops -- cat /home/devops/.ssh/id_ed25519.pub | Out-String).Trim()
}
if ($pubKey -notmatch '^ssh-') { throw 'Could not read the control node public key' }

foreach ($n in $nodes) {
    $dir  = Join-Path $VmRoot $n.Name
    $seed = Join-Path $dir 'seed'
    $disk = Join-Path $dir "$($n.Name).vmdk"
    $vmx  = Join-Path $dir "$($n.Name).vmx"
    New-Item -ItemType Directory -Force -Path $seed | Out-Null

    if (-not (Test-Path $disk)) {
        Write-Host "[$($n.Name)] converting base disk"
        & $vdisk -r $BaseVmdk -t 0 $disk | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "vdiskmanager convert failed for $($n.Name)" }
        & $vdisk -x $DiskSize $disk | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "vdiskmanager expand failed for $($n.Name)" }
    }

    $vars = @{ HOSTNAME = $n.Name; IP = $n.Ip; MAC = $n.Mac; GATEWAY = $gateway; SSH_PUBLIC_KEY = $pubKey }
    foreach ($f in 'user-data', 'meta-data', 'network-config') {
        $text = Get-Content (Join-Path $tplDir "$f.tpl") -Raw
        foreach ($k in $vars.Keys) { $text = $text.Replace("{{$k}}", $vars[$k]) }
        Write-Lf (Join-Path $seed $f) $text
    }

    $wslSeed = ConvertTo-WslPath $seed
    wsl -d $WslDistro -u devops -- genisoimage -quiet -output "$wslSeed/../seed.iso" -volid cidata -joliet -rock "$wslSeed/user-data" "$wslSeed/meta-data" "$wslSeed/network-config"
    if ($LASTEXITCODE -ne 0) { throw "seed ISO build failed for $($n.Name)" }

    $vmxText = @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "20"
displayName = "$($n.Name)"
guestOS = "ubuntu-64"
memsize = "$($n.MemMB)"
numvcpus = "$($n.Cpu)"
cpuid.coresPerSocket = "$($n.Cpu)"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
vmci0.present = "TRUE"
hpet0.present = "TRUE"
scsi0.present = "TRUE"
scsi0.virtualDev = "pvscsi"
scsi0:0.present = "TRUE"
scsi0:0.fileName = "$($n.Name).vmdk"
sata0.present = "TRUE"
sata0:1.present = "TRUE"
sata0:1.deviceType = "cdrom-image"
sata0:1.fileName = "seed.iso"
ethernet0.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.virtualDev = "vmxnet3"
ethernet0.addressType = "static"
ethernet0.address = "$($n.Mac)"
floppy0.present = "FALSE"
usb.present = "FALSE"
sound.present = "FALSE"
tools.syncTime = "TRUE"
uuid.action = "create"
msg.autoAnswer = "TRUE"
"@
    if (-not (Test-Path $vmx)) { Write-Lf $vmx $vmxText }
    Write-Host "[$($n.Name)] ready: $vmx"

    if ($Start) {
        & $vmrun -T ws start $vmx nogui
        if ($LASTEXITCODE -ne 0) { throw "vmrun start failed for $($n.Name)" }
        Write-Host "[$($n.Name)] started ($($n.Ip))"
    }
}
