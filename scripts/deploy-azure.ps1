param(
  [string]$RG = "parcs-java-rg",
  [string]$Location = $(if ($env:LOCATION) { $env:LOCATION } elseif ($env:REGION) { $env:REGION } else { "uksouth" }),
  [string]$VmSize = $(if ($env:VM_SIZE) { $env:VM_SIZE } else { "auto" }),
  [string]$AdminUser = "azureuser",
  [int]$DaemonCount = $(if ($env:DAEMON_COUNT) { [int]$env:DAEMON_COUNT } else { 2 }),
  [int]$WorkersPerDaemon = $(if ($env:WORKERS_PER_DAEMON) { [int]$env:WORKERS_PER_DAEMON } elseif ($env:WORKERS_PER_VM) { [int]$env:WORKERS_PER_VM } else { 1 }),
  [int]$AppOnHosts = $(if ($env:APP_ON_HOSTS) { [int]$env:APP_ON_HOSTS } else { 0 }),
  [string]$Image = "Ubuntu2204",
  [string]$SecurityType = $(if ($env:SECURITY_TYPE) { $env:SECURITY_TYPE } else { "" })
)

$ErrorActionPreference = "Stop"
$AutoVmSize = ($VmSize -eq "auto")
$SelectedSizeCandidates = @()
if ($DaemonCount -lt 1) { throw "DaemonCount must be >= 1" }
if ($WorkersPerDaemon -lt 1) { throw "WorkersPerDaemon must be >= 1" }
$TotalWorkers = $DaemonCount * $WorkersPerDaemon

function Require-Command($Name) {
  if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
    throw "Missing command: $Name"
  }
}
Require-Command az

function Test-SkuAvailable($Loc, $Size) {
  # Permissive pre-check: verify only that the SKU exists in the region.
  # Some Azure subscriptions report restrictions even when creation can still be
  # attempted, so the real check is Invoke-AzVmCreate with fallback candidates.
  $query = "length([?name=='$Size'])"
  try {
    $count = az vm list-skus --location $Loc --resource-type virtualMachines --all --query $query -o tsv 2>$null
    return ([int]$count -gt 0)
  } catch {
    return $false
  }
}

function Select-LocationAndSku {
  $regionCandidates = @()
  if ($env:REGIONS) { $regionCandidates += ($env:REGIONS -split '\s+') } else { $regionCandidates += @($Location, "northeurope", "westeurope", "swedencentral", "germanywestcentral", "francecentral", "polandcentral") }
  $sizeCandidates = @()
  if ($env:VM_SIZES) {
    $sizeCandidates += ($env:VM_SIZES -split '\s+')
  } elseif ($VmSize -eq "auto") {
    $sizeCandidates += @("Standard_B1ls", "Standard_B1s", "Standard_B1ms", "Standard_B2ls_v2", "Standard_B2ats_v2", "Standard_B2ts_v2", "Standard_B2s_v2", "Standard_B2s", "Standard_B2ms", "Standard_D2s_v5", "Standard_D2s_v4")
  } else {
    $sizeCandidates += @($VmSize)
  }
  $script:SelectedSizeCandidates = $sizeCandidates

  Write-Host "Checking Azure VM SKU availability before creating resources..."
  Write-Host "Candidate regions: $($regionCandidates -join ' ')"
  Write-Host "Candidate sizes, cheapest/smallest first: $($sizeCandidates -join ' ')"

  foreach ($loc in $regionCandidates) {
    foreach ($size in $sizeCandidates) {
      Write-Host "Checking $size in $loc ..."
      if (Test-SkuAvailable $loc $size) {
        $script:Location = $loc
        $script:VmSize = $size
        Write-Host "Selected cheapest available VM size from candidate list: $script:VmSize in $script:Location"
        return
      }
    }
  }

  throw "Could not find an available VM SKU from the candidate list. Refusing to call az vm create with VM_SIZE=auto. Try setting VM_SIZES='Standard_B1ls Standard_B1s Standard_B1ms Standard_B2s Standard_B2ms Standard_D2s_v5'."
}

if ($SecurityType) { Write-Host "Security type: $SecurityType" } else { Write-Host "Security type: Azure default (not passed to az vm create)" }
az account show 1>$null
if ($LASTEXITCODE -ne 0) { throw "Please run: az login" }
Select-LocationAndSku

$ProjectDir = Resolve-Path (Join-Path $PSScriptRoot "..")
$Archive = Join-Path $env:TEMP "parcs-java-wordcount.zip"
if (Test-Path $Archive) { Remove-Item $Archive -Force }
Compress-Archive -Path (Join-Path $ProjectDir "*") -DestinationPath $Archive -Force

az provider register --namespace Microsoft.Compute --wait 1>$null
az provider register --namespace Microsoft.Network --wait 1>$null
az provider register --namespace Microsoft.Storage --wait 1>$null

az group create --name $RG --location $Location 1>$null

function Wait-VNet {
  for ($i = 0; $i -lt 60; $i++) {
    az network vnet show -g $RG -n parcs-vnet 1>$null 2>$null
    if ($LASTEXITCODE -eq 0) { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}

function Wait-Subnet {
  for ($i = 0; $i -lt 60; $i++) {
    az network vnet subnet show -g $RG --vnet-name parcs-vnet -n parcs-subnet 1>$null 2>$null
    if ($LASTEXITCODE -eq 0) { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}

function Wait-Nsg {
  for ($i = 0; $i -lt 60; $i++) {
    az network nsg show -g $RG -n parcs-nsg 1>$null 2>$null
    if ($LASTEXITCODE -eq 0) { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}

Write-Host "Creating or reusing virtual network and subnet..."
az network vnet show -g $RG -n parcs-vnet 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
  az network vnet create -g $RG -n parcs-vnet --location $Location --address-prefixes 10.10.0.0/16 --subnet-name parcs-subnet --subnet-prefixes 10.10.1.0/24 1>$null
  if ($LASTEXITCODE -ne 0) { throw "Failed to create VNet parcs-vnet" }
} else {
  Write-Host "Virtual network already exists, skipping"
}
if (-not (Wait-VNet)) { throw "VNet parcs-vnet was not visible after creation. Delete $RG and retry." }

az network vnet subnet show -g $RG --vnet-name parcs-vnet -n parcs-subnet 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
  Write-Host "Creating subnet..."
  az network vnet subnet create -g $RG --vnet-name parcs-vnet -n parcs-subnet --address-prefixes 10.10.1.0/24 1>$null
  if ($LASTEXITCODE -ne 0) { throw "Failed to create subnet parcs-subnet" }
} else {
  Write-Host "Subnet already exists, skipping"
}
if (-not (Wait-Subnet)) { throw "Subnet parcs-subnet was not visible after creation. Delete $RG and retry." }

Write-Host "Creating or reusing NSG..."
az network nsg show -g $RG -n parcs-nsg 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
  az network nsg create -g $RG -n parcs-nsg --location $Location 1>$null
  if ($LASTEXITCODE -ne 0) { throw "Failed to create NSG parcs-nsg" }
} else {
  Write-Host "NSG already exists, skipping"
}
if (-not (Wait-Nsg)) { throw "NSG parcs-nsg was not visible after creation. Delete $RG and retry." }

az network nsg rule show -g $RG --nsg-name parcs-nsg -n allow-ssh 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
  az network nsg rule create -g $RG --nsg-name parcs-nsg -n allow-ssh --priority 1000 --access Allow --protocol Tcp --direction Inbound --source-address-prefixes Internet --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges 22 1>$null
}
az network nsg rule show -g $RG --nsg-name parcs-nsg -n allow-parcs-internal 1>$null 2>$null
if ($LASTEXITCODE -ne 0) {
  az network nsg rule create -g $RG --nsg-name parcs-nsg -n allow-parcs-internal --priority 1010 --access Allow --protocol '*' --direction Inbound --source-address-prefixes 10.10.0.0/16 --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges '*' 1>$null
}

Write-Host "NSG rules are ready; NSG will be attached directly to each VM NIC"

function Invoke-AzVmCreate($Name, $Role, $Size) {
  $NicName = "$Name-nic"
  $PipName = "$Name-pip"

  # Create networking explicitly. This avoids az vm create trying to create a
  # default 10.0.0.0/24 subnet instead of using the existing parcs-subnet.
  az network public-ip create -g $RG -n $PipName --location $Location --sku Standard --allocation-method Static 1>$null
  if ($LASTEXITCODE -ne 0) { return $LASTEXITCODE }

  $SubnetId = az network vnet subnet show -g $RG --vnet-name parcs-vnet -n parcs-subnet --query id -o tsv
  if ($LASTEXITCODE -ne 0 -or -not $SubnetId) { return 1 }
  $NsgId = az network nsg show -g $RG -n parcs-nsg --query id -o tsv
  if ($LASTEXITCODE -ne 0 -or -not $NsgId) { return 1 }
  $PipId = az network public-ip show -g $RG -n $PipName --query id -o tsv
  if ($LASTEXITCODE -ne 0 -or -not $PipId) { return 1 }

  az network nic create -g $RG -n $NicName --location $Location --subnet $SubnetId --network-security-group $NsgId --public-ip-address $PipId 1>$null
  if ($LASTEXITCODE -ne 0) { return $LASTEXITCODE }

  $args = @(
    "vm", "create",
    "-g", $RG,
    "-n", $Name,
    "--location", $Location,
    "--image", $Image,
    "--size", $Size,
    "--admin-username", $AdminUser,
    "--generate-ssh-keys",
    "--nics", $NicName,
    "--tags", "project=parcs-java", "role=$Role"
  )

  # Do not pass --security-type Standard by default. Some subscriptions reject it
  # unless Microsoft.Compute preview features are registered.
  if ($SecurityType) {
    $args += @("--security-type", $SecurityType)
  }

  & az @args 1>$null
  return $LASTEXITCODE
}



function Cleanup-VmArtifacts($Name) {
  Write-Host "Cleaning up partial resources for $Name before retry"

  az vm show -g $RG -n $Name 1>$null 2>$null
  if ($LASTEXITCODE -eq 0) {
    az vm delete -g $RG -n $Name --yes 1>$null 2>$null
  }

  for ($i = 0; $i -lt 60; $i++) {
    az vm show -g $RG -n $Name 1>$null 2>$null
    if ($LASTEXITCODE -ne 0) { break }
    Start-Sleep -Seconds 5
  }

  az network nic delete -g $RG -n "${Name}-nic" 1>$null 2>$null
  az network nic delete -g $RG -n "${Name}VMNic" 1>$null 2>$null
  az network public-ip delete -g $RG -n "${Name}-pip" 1>$null 2>$null
  az network public-ip delete -g $RG -n "${Name}PublicIP" 1>$null 2>$null

  $disks = az disk list -g $RG --query "[?starts_with(name, '$Name')].name" -o tsv 2>$null
  if ($disks) {
    foreach ($disk in ($disks -split "`n")) {
      if ($disk.Trim().Length -gt 0) {
        az disk delete -g $RG -n $disk --yes 1>$null 2>$null
      }
    }
  }

  Start-Sleep -Seconds 5
}

function Create-VM($Name, $Role = $Name) {
  $exists = az vm show -g $RG -n $Name 2>$null
  if ($LASTEXITCODE -eq 0) {
    Write-Host "VM $Name already exists, skipping creation"
    return
  }

  if ($AutoVmSize) {
    foreach ($candidate in $SelectedSizeCandidates) {
      if ($candidate -eq "auto") { continue }
      Write-Host "Creating VM $Name in $Location with candidate size $candidate..."
      Invoke-AzVmCreate $Name $Role $candidate
      if ($LASTEXITCODE -eq 0) {
        Write-Host "Created VM $Name with size $candidate"
        return
      }
      Write-Host "Candidate $candidate failed for $Name; trying the next cheapest candidate..."
      Cleanup-VmArtifacts $Name
    }
    throw "Could not create $Name in $Location with any candidate VM size. Try another region: `$env:REGION='northeurope'; `$env:VM_SIZE='auto'; ./scripts/deploy-azure.ps1"
  }

  Write-Host "Creating VM $Name in $Location with size $VmSize..."
  Invoke-AzVmCreate $Name $Role $VmSize
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to create VM $Name in $Location with size $VmSize. Try: `$env:VM_SIZE='auto'; `$env:REGIONS='northeurope swedencentral germanywestcentral francecentral'; ./scripts/deploy-azure.ps1"
  }
}


Create-VM "hosts-server" "hosts-server"
for ($i = 1; $i -le $DaemonCount; $i++) { Create-VM "daemon-$i" "daemon" }
if ($AppOnHosts -eq 1) { Write-Host "Skipping separate app VM because APP_ON_HOSTS=1" } else { Create-VM "app" "app" }

$InstallJava = @'
sudo apt-get update && sudo apt-get install -y openjdk-11-jdk wget make git unzip && mkdir -p $RemoteParcsDir $RemoteProjectDir && sudo chown -R $AdminUser:$AdminUser $RemoteHome
'@

function Get-VmPublicIp($VmName) {
  return (az vm list-ip-addresses -g $RG -n $VmName --query "[0].virtualMachine.network.publicIpAddresses[0].ipAddress" -o tsv)
}

function Wait-Ssh($Ip) {
  for ($i = 0; $i -lt 60; $i++) {
    ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$AdminUser@$Ip" "true" 1>$null 2>$null
    if ($LASTEXITCODE -eq 0) { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}

function Copy-ProjectToVm($VmName) {
  Write-Host "Installing base packages on $VmName before project upload"
  az vm run-command invoke -g $RG -n $VmName --command-id RunShellScript --scripts $InstallJava 1>$null
  if ($LASTEXITCODE -ne 0) { throw "Failed to install base packages on $VmName" }

  $ip = Get-VmPublicIp $VmName
  if (-not $ip) { throw "Could not determine public IP for $VmName" }

  Write-Host "Waiting for SSH on $VmName ($ip)"
  if (-not (Wait-Ssh $ip)) { throw "SSH did not become ready on $VmName ($ip)" }

  Write-Host "Uploading project archive to $VmName ($ip) with scp"
  scp -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null $Archive "$AdminUser@$ip`:/tmp/project.zip"
  if ($LASTEXITCODE -ne 0) { throw "scp upload failed for $VmName" }

  $extractScript = @"
set -e
rm -rf $RemoteProjectDir && mkdir -p $RemoteProjectDir
unzip -q /tmp/project.zip -d $RemoteProjectDir
rm -f /tmp/project.zip
chown -R $AdminUser:$AdminUser $RemoteProjectDir
ls -la $RemoteProjectDir | head
"@
  Write-Host "Extracting project files on $VmName"
  az vm run-command invoke -g $RG -n $VmName --command-id RunShellScript --scripts $extractScript 1>$null
  if ($LASTEXITCODE -ne 0) { throw "Failed to extract project on $VmName" }
}

Write-Host "Copying project files to all created VMs"
Copy-ProjectToVm "hosts-server"
for ($i = 1; $i -le $DaemonCount; $i++) { Copy-ProjectToVm "daemon-$i" }
if ($AppOnHosts -ne 1) { Copy-ProjectToVm "app" }

for ($i = 1; $i -le $DaemonCount; $i++) {
  $script = @"
$InstallJava
cd $RemoteParcsDir
wget -q -O Daemon.jar https://github.com/lionell/labs/raw/master/parcs/Daemon/Daemon.jar
pkill -f Daemon.jar || true
nohup java -jar Daemon.jar > daemon.log 2>&1 &
"@
  az vm run-command invoke -g $RG -n "daemon-$i" --command-id RunShellScript --scripts $script 1>$null
}

$HostLines = @()
for ($i = 1; $i -le $DaemonCount; $i++) {
  $ip = az vm list-ip-addresses -g $RG -n "daemon-$i" --query "[0].virtualMachine.network.privateIpAddresses[0]" -o tsv
  Write-Host "daemon-$i private IP: $ip; registering $WorkersPerDaemon worker slot(s) for this VM"
  for ($slot = 1; $slot -le $WorkersPerDaemon; $slot++) { $HostLines += $ip }
}
$HostsEscaped = ($HostLines -join "`n") + "`n"
$HostScript = @"
$InstallJava
cd $RemoteParcsDir
wget -q -O TCPHostsServer.jar https://github.com/lionell/labs/raw/master/parcs/HostsServer/TCPHostsServer.jar
cat > hosts.list <<'HOSTSEOF'
$HostsEscaped
HOSTSEOF
pkill -f TCPHostsServer.jar || true
nohup java -jar TCPHostsServer.jar > hosts-server.log 2>&1 &
"@
az vm run-command invoke -g $RG -n hosts-server --command-id RunShellScript --scripts $HostScript 1>$null

$HostIp = az vm list-ip-addresses -g $RG -n hosts-server --query "[0].virtualMachine.network.privateIpAddresses[0]" -o tsv
$AppVm = $(if ($AppOnHosts -eq 1) { "hosts-server" } else { "app" })
$AppScript = @"
$InstallJava
cd $RemoteProjectDir
mkdir -p out/runtime
echo '$HostIp' > out/server
echo '$HostIp' > out/runtime/server
cat > out/runtime/hosts.list <<'HOSTSEOF'
$HostsEscaped
HOSTSEOF
make deps
make all
"@
az vm run-command invoke -g $RG -n $AppVm --command-id RunShellScript --scripts $AppScript 1>$null

$AppPublicIp = az vm list-ip-addresses -g $RG -n $AppVm --query "[0].virtualMachine.network.publicIpAddresses[0].ipAddress" -o tsv
Write-Host "Done. Resource group: $RG"
Write-Host "Hosts-server private IP: $HostIp"
Write-Host "Application VM: $AppVm"
Write-Host "App public IP: $AppPublicIp"
Write-Host "Daemon VMs: $DaemonCount"
Write-Host "Worker slots per daemon VM: $WorkersPerDaemon"
Write-Host "Total PARCS worker slots: $TotalWorkers"
Write-Host "SSH: ssh $AdminUser@$AppPublicIp"
Write-Host "Run on app VM: cd $RemoteProjectDir && make run-seq && make run-parcs WORKERS=$TotalWorkers"
Write-Host "Destroy all resources: ./scripts/destroy-azure.ps1"
