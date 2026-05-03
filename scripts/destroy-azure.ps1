param(
  [string]$RG = $(if ($env:RG) { $env:RG } else { "parcs-java-rg" }),
  [string]$NetworkWatcherRG = $(if ($env:NETWORK_WATCHER_RG) { $env:NETWORK_WATCHER_RG } else { "NetworkWatcherRG" }),
  [bool]$DeleteNetworkWatcherRG = $(if ($env:DELETE_NETWORK_WATCHER_RG) { [bool]::Parse($env:DELETE_NETWORK_WATCHER_RG) } else { $true })
)

$ErrorActionPreference = "Stop"

Write-Host "Deleting main resource group: $RG"
az group delete --name $RG --yes --no-wait
Write-Host "Deletion started for resource group: $RG"

if ($DeleteNetworkWatcherRG) {
  az group show --name $NetworkWatcherRG 1>$null 2>$null
  if ($LASTEXITCODE -eq 0) {
    Write-Host "Deleting Azure Network Watcher resource group: $NetworkWatcherRG"
    az group delete --name $NetworkWatcherRG --yes --no-wait
    Write-Host "Deletion started for resource group: $NetworkWatcherRG"
  } else {
    Write-Host "Network Watcher resource group not found: $NetworkWatcherRG"
  }
} else {
  Write-Host "Skipping Network Watcher resource group deletion."
}
