#!/usr/bin/env bash
set -euo pipefail

RG="${RG:-parcs-java-rg}"
DELETE_NETWORK_WATCHER_RG="${DELETE_NETWORK_WATCHER_RG:-1}"
NETWORK_WATCHER_RG="${NETWORK_WATCHER_RG:-NetworkWatcherRG}"

echo "Deleting main resource group: $RG"
az group delete --name "$RG" --yes --no-wait
echo "Deletion started for resource group: $RG"

if [[ "$DELETE_NETWORK_WATCHER_RG" == "1" ]]; then
  if az group show --name "$NETWORK_WATCHER_RG" >/dev/null 2>&1; then
    echo "Deleting Azure Network Watcher resource group: $NETWORK_WATCHER_RG"
    az group delete --name "$NETWORK_WATCHER_RG" --yes --no-wait
    echo "Deletion started for resource group: $NETWORK_WATCHER_RG"
  else
    echo "Network Watcher resource group not found: $NETWORK_WATCHER_RG"
  fi
else
  echo "Skipping Network Watcher resource group deletion. Set DELETE_NETWORK_WATCHER_RG=1 to delete it."
fi
