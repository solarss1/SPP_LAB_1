#!/usr/bin/env bash
set -euo pipefail

# Optional debug mode:
# DEBUG=1 ./scripts/deploy-azure.sh
if [[ "${DEBUG:-0}" == "1" ]]; then
  set -x
fi

RG="${RG:-parcs-java-rg}"
# Azure region. Both REGION and LOCATION are supported.
# REGION is more convenient for Bash: REGION=uksouth ./scripts/deploy-azure.sh
LOCATION="${LOCATION:-${REGION:-uksouth}}"
VM_SIZE="${VM_SIZE:-auto}"
ADMIN_USER="${ADMIN_USER:-azureuser}"
DAEMON_COUNT="${DAEMON_COUNT:-2}"
APP_ON_HOSTS="${APP_ON_HOSTS:-0}"
# Number of PARCS worker slots registered for each daemon VM.
# This does not start several Daemon.jar processes on the same VM; instead it
# repeats the daemon private IP in hosts.list, so PARCS may schedule several
# points to the same daemon machine. Useful for Azure subscriptions with low vCPU quota.
WORKERS_PER_DAEMON="${WORKERS_PER_DAEMON:-1}"
IMAGE="${IMAGE:-Ubuntu2204}"
# Avoid Azure CLI defaulting to Trusted Launch for small/cheap VM SKUs.
# Some B-series SKUs fail with Trusted Launch even though they are valid VM sizes.
SECURITY_TYPE="${SECURITY_TYPE:-}"
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCHIVE="/tmp/parcs-java-wordcount.tar.gz"
REMOTE_HOME="/home/$ADMIN_USER"
REMOTE_PROJECT_DIR="$REMOTE_HOME/wordcount-parcs"
REMOTE_PARCS_DIR="$REMOTE_HOME/parcs"

log() { printf '\n[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || { echo "Missing command: $1"; exit 1; }; }

require_cmd az
require_cmd tar
require_cmd python3
require_cmd ssh
require_cmd scp

if ! [[ "$DAEMON_COUNT" =~ ^[0-9]+$ ]] || [[ "$DAEMON_COUNT" -lt 1 ]]; then
  echo "ERROR: DAEMON_COUNT must be a positive integer."
  exit 1
fi
if ! [[ "$WORKERS_PER_DAEMON" =~ ^[0-9]+$ ]] || [[ "$WORKERS_PER_DAEMON" -lt 1 ]]; then
  echo "ERROR: WORKERS_PER_DAEMON must be a positive integer."
  exit 1
fi
TOTAL_WORKERS=$((DAEMON_COUNT * WORKERS_PER_DAEMON))

# Candidate fallback lists. They are ordered approximately from cheapest/smallest to more expensive.
# The script never passes VM_SIZE=auto to Azure. "auto" means: select the first available
# SKU from VM_SIZES and REGIONS, then use the selected concrete value for all VMs.
AUTO_VM_SIZE=0
if [[ "$VM_SIZE" == "auto" ]]; then
  AUTO_VM_SIZE=1
fi

REGIONS="${REGIONS:-$LOCATION northeurope westeurope swedencentral germanywestcentral francecentral polandcentral}"
if [[ -n "${VM_SIZES:-}" ]]; then
  : # keep user-provided list
elif [[ "$AUTO_VM_SIZE" == "1" ]]; then
  # Very small/cheap first. B1ls can be slow, but it is enough for a lab demo.
  # If Java/PARCS is too slow, override with VM_SIZES="Standard_B1ms Standard_B2s Standard_D2s_v5".
  VM_SIZES="Standard_B1ls Standard_B1s Standard_B1ms Standard_B2ls_v2 Standard_B2ats_v2 Standard_B2ts_v2 Standard_B2s_v2 Standard_B2s Standard_B2ms Standard_D2s_v5 Standard_D2s_v4"
else
  VM_SIZES="$VM_SIZE"
fi

sku_json_for_region() {
  local loc="$1"
  az vm list-skus \
    --location "$loc" \
    --resource-type virtualMachines \
    --all \
    -o json 2>/dev/null || echo '[]'
}

is_sku_available_from_json() {
  local size="$1"
  # Azure list-skus often reports capacity/subscription restrictions even for SKUs
  # that can still be created later, or reports valid sizes only during create errors.
  # Therefore this pre-check is intentionally permissive: it only verifies that the
  # SKU exists in the region. The real availability check is the actual az vm create
  # fallback loop below.
  python3 -c 'import json, sys
size = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
for item in data:
    if item.get("name") == size:
        sys.exit(0)
sys.exit(1)' "$size"
}

select_location_and_size() {
  local loc size sku_json selected=""
  log "Checking Azure VM SKU availability before creating resources"
  log "Candidate regions: $REGIONS"
  log "Candidate sizes, cheapest/smallest first: $VM_SIZES"

  for loc in $REGIONS; do
    log "Loading SKU list for $loc ..."
    sku_json="$(sku_json_for_region "$loc")"
    for size in $VM_SIZES; do
      log "Checking $size in $loc ..."
      if printf '%s' "$sku_json" | is_sku_available_from_json "$size"; then
        LOCATION="$loc"
        VM_SIZE="$size"
        selected="1"
        log "Selected cheapest available VM size from candidate list: $VM_SIZE in $LOCATION"
        break 2
      fi
    done
  done

  if [[ -z "$selected" ]]; then
    echo "ERROR: Could not find an available VM SKU from the candidate list."
    echo "Regions checked: $REGIONS"
    echo "Sizes checked: $VM_SIZES"
    echo "Try a wider list, for example:"
    echo "  VM_SIZE=auto REGIONS=\"uksouth northeurope swedencentral germanywestcentral francecentral\" VM_SIZES=\"Standard_B1ls Standard_B1s Standard_B1ms Standard_B2s Standard_B2ms Standard_D2s_v5\" ./scripts/deploy-azure.sh"
    exit 1
  fi

  if [[ "$VM_SIZE" == "auto" ]]; then
    echo "ERROR: Internal error: VM_SIZE remained 'auto'. Refusing to call az vm create with an invalid size."
    exit 1
  fi
}

if ! az account show >/dev/null 2>&1; then
  echo "Please run: az login"
  exit 1
fi

SUB_ID="$(az account show --query id -o tsv)"
log "Using Azure subscription: $SUB_ID"
log "Resource group: $RG"
log "Candidate location(s): $REGIONS"
log "Candidate VM size(s): $VM_SIZES"
log "Tip: cheapest available selection is the default. Override as REGION=uksouth VM_SIZE=Standard_D2s_v5 ./scripts/deploy-azure.sh"
log "Daemon VM count: $DAEMON_COUNT"
log "Worker slots per daemon VM: $WORKERS_PER_DAEMON"
log "Total PARCS worker slots: $TOTAL_WORKERS"
if [[ "$APP_ON_HOSTS" == "1" ]]; then
  log "App VM mode: app will run on hosts-server VM (APP_ON_HOSTS=1)"
else
  log "App VM mode: separate app VM"
fi
if [[ -n "$SECURITY_TYPE" ]]; then
  log "Security type: $SECURITY_TYPE"
else
  log "Security type: Azure default (not passed to az vm create)"
fi

register_provider() {
  local ns="$1"
  local state
  state="$(az provider show --namespace "$ns" --query registrationState -o tsv 2>/dev/null || echo NotRegistered)"
  if [[ "$state" == "Registered" ]]; then
    log "Provider $ns already registered"
    return 0
  fi

  log "Registering provider $ns. This can take several minutes on a new subscription..."
  az provider register --namespace "$ns" --only-show-errors >/dev/null || true

  for _ in $(seq 1 60); do
    state="$(az provider show --namespace "$ns" --query registrationState -o tsv 2>/dev/null || echo Registering)"
    log "Provider $ns state: $state"
    if [[ "$state" == "Registered" ]]; then
      return 0
    fi
    sleep 10
  done

  echo "ERROR: Provider $ns was not registered after waiting. Try again later or register it manually in Azure Portal."
  exit 1
}

diagnose_latest_deployment_failure() {
  local name="$1"
  local dep
  dep="$(az deployment group list -g "$RG" --query "reverse(sort_by([?starts_with(name, 'vm_deploy_')], &properties.timestamp))[0].name" -o tsv 2>/dev/null || true)"
  if [[ -z "$dep" || "$dep" == "None" ]]; then
    return 0
  fi
  echo "Azure deployment diagnostics for $name (deployment: $dep):"
  az deployment group operation list \
    -g "$RG" \
    -n "$dep" \
    --query "[].{state:properties.provisioningState,type:properties.targetResource.resourceType,name:properties.targetResource.resourceName,message:properties.statusMessage.error.message,code:properties.statusMessage.error.code}" \
    -o table 2>/dev/null || true
}

try_az_vm_create() (
  set -euo pipefail
  local name="$1"
  local role="$2"
  local size="$3"
  local log_file="/tmp/az-vm-create-${name}-${size}.log"
  local nic_name="${name}-nic"
  local pip_name="${name}-pip"
  local security_args=()
  local subnet_id nsg_id pip_id

  : >"$log_file"

  # Create networking explicitly. This avoids an Azure CLI bug where az vm create
  # sometimes ignores an existing subnet and tries to create a default 10.0.0.0/24
  # subnet, producing: Subnet(parcs-subnet) does not exist.
  az network public-ip create \
    -g "$RG" \
    -n "$pip_name" \
    --location "$LOCATION" \
    --sku Standard \
    --allocation-method Static \
    --only-show-errors \
    -o none >>"$log_file" 2>&1

  subnet_id="$(az network vnet subnet show -g "$RG" --vnet-name parcs-vnet -n parcs-subnet --query id -o tsv 2>>"$log_file")"
  nsg_id="$(az network nsg show -g "$RG" -n parcs-nsg --query id -o tsv 2>>"$log_file")"
  pip_id="$(az network public-ip show -g "$RG" -n "$pip_name" --query id -o tsv 2>>"$log_file")"

  if [[ -z "$subnet_id" || -z "$nsg_id" || -z "$pip_id" ]]; then
    echo "ERROR: Could not resolve subnet_id / nsg_id / pip_id" >>"$log_file"
    echo "subnet_id=$subnet_id" >>"$log_file"
    echo "nsg_id=$nsg_id" >>"$log_file"
    echo "pip_id=$pip_id" >>"$log_file"
    return 1
  fi

  az network nic create \
    -g "$RG" \
    -n "$nic_name" \
    --location "$LOCATION" \
    --subnet "$subnet_id" \
    --network-security-group "$nsg_id" \
    --public-ip-address "$pip_id" \
    --only-show-errors \
    -o none >>"$log_file" 2>&1

  # SECURITY_TYPE is optional. Do not pass --security-type Standard by default:
  # on some subscriptions Azure rejects it unless a preview feature is registered.
  if [[ -n "$SECURITY_TYPE" ]]; then
    security_args=(--security-type "$SECURITY_TYPE")
  fi

  az vm create \
    -g "$RG" \
    -n "$name" \
    --location "$LOCATION" \
    --image "$IMAGE" \
    --size "$size" \
    --admin-username "$ADMIN_USER" \
    --generate-ssh-keys \
    --nics "$nic_name" \
    "${security_args[@]}" \
    --tags project=parcs-java role="$role" \
    --only-show-errors \
    -o none >>"$log_file" 2>&1
)


cleanup_vm_artifacts() {
  local name="$1"
  log "Cleaning up partial resources for $name before retry"

  if az vm show -g "$RG" -n "$name" >/dev/null 2>&1; then
    az vm delete -g "$RG" -n "$name" --yes --only-show-errors -o none || true
  fi

  # Wait until the VM name can be reused. Using --no-wait here causes the next
  # candidate size to fail because Azure is still deleting the previous attempt.
  for _ in $(seq 1 60); do
    if ! az vm show -g "$RG" -n "$name" >/dev/null 2>&1; then
      break
    fi
    sleep 5
  done

  az network nic delete -g "$RG" -n "${name}-nic" --only-show-errors -o none >/dev/null 2>&1 || true
  az network nic delete -g "$RG" -n "${name}VMNic" --only-show-errors -o none >/dev/null 2>&1 || true
  az network public-ip delete -g "$RG" -n "${name}-pip" --only-show-errors -o none >/dev/null 2>&1 || true
  az network public-ip delete -g "$RG" -n "${name}PublicIP" --only-show-errors -o none >/dev/null 2>&1 || true

  # Remove orphan OS disks created by failed VM attempts. Disk names vary by CLI
  # version, so find them by prefix.
  for disk in $(az disk list -g "$RG" --query "[?starts_with(name, '${name}')].name" -o tsv 2>/dev/null || true); do
    az disk delete -g "$RG" -n "$disk" --yes --only-show-errors -o none >/dev/null 2>&1 || true
  done

  sleep 5
}

cleanup_network_for_region_retry() {
  log "Cleaning up network resources before trying another region"
  # This is only used before any VM was successfully created.
  az network nsg delete -g "$RG" -n parcs-nsg --only-show-errors -o none >/dev/null 2>&1 || true
  az network vnet delete -g "$RG" -n parcs-vnet --only-show-errors -o none >/dev/null 2>&1 || true
  sleep 10
}


create_vm() {
  local name="$1"
  local role="$2"
  local size rc log_file

  if az vm show -g "$RG" -n "$name" >/dev/null 2>&1; then
    log "VM $name already exists, skipping creation"
    return 0
  fi

  if [[ "$AUTO_VM_SIZE" == "1" ]]; then
    # Try the cheapest candidates by doing a real create call. list-skus is only a
    # weak hint; capacity/quota failures are only known reliably when Azure tries
    # to allocate the VM. Each VM may use the cheapest candidate that succeeds.
    for size in $VM_SIZES; do
      if [[ "$size" == "auto" ]]; then
        continue
      fi

      log "Creating VM $name ($role) in $LOCATION with candidate size $size. This usually takes 2-5 minutes..."
      set +e
      try_az_vm_create "$name" "$role" "$size"
      rc=$?
      set -e
      if [[ $rc -eq 0 ]]; then
        log "Created VM $name with size $size"
        return 0
      fi

      echo "Candidate $size failed for $name; trying the next cheapest candidate..."
      log_file="/tmp/az-vm-create-${name}-${size}.log"
      if [[ -f "$log_file" ]]; then
        tail -n 40 "$log_file" || true
      fi
      diagnose_latest_deployment_failure "$name"
      cleanup_vm_artifacts "$name"
    done

    echo "ERROR: Could not create $name in $LOCATION with any candidate VM size."
    echo "Try another region or wider candidates, for example:"
    echo "  REGION=northeurope VM_SIZE=auto VM_SIZES=\"Standard_B1ms Standard_B2s Standard_D2s_v5 Standard_D2s_v4\" ./scripts/deploy-azure.sh"
    exit 1
  fi

  log "Creating VM $name ($role) in $LOCATION with size $VM_SIZE. This usually takes 2-5 minutes..."
  set +e
  try_az_vm_create "$name" "$role" "$VM_SIZE"
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    echo ""
    echo "ERROR: Failed to create VM $name in location $LOCATION with size $VM_SIZE."
    echo "Most likely this VM size is unavailable in this region or your subscription has a quota/capacity restriction."
    log_file="/tmp/az-vm-create-${name}-${VM_SIZE}.log"
    if [[ -f "$log_file" ]]; then
      tail -n 60 "$log_file" || true
    fi
    diagnose_latest_deployment_failure "$name"
    echo "Try one of these examples:"
    echo "  REGION=northeurope VM_SIZE=auto ./scripts/deploy-azure.sh"
    echo "  VM_SIZE=auto REGIONS=\"uksouth northeurope swedencentral germanywestcentral francecentral\" ./scripts/deploy-azure.sh"
    echo "  az vm list-skus --location northeurope --resource-type virtualMachines --all -o table"
    exit $rc
  fi
}

run_remote() {
  local vm="$1"
  local description="$2"
  local script="$3"

  log "$description on $vm. This may take a few minutes..."
  az vm run-command invoke \
    -g "$RG" \
    -n "$vm" \
    --command-id RunShellScript \
    --scripts "$script" \
    --query "value[0].message" \
    -o tsv
}

log "Registering required resource providers"
register_provider Microsoft.Compute
register_provider Microsoft.Network
register_provider Microsoft.Storage

ensure_resource_group() {
  log "Creating or reusing resource group"
  local state
  state="$(az group show --name "$RG" --query properties.provisioningState -o tsv 2>/dev/null || true)"
  if [[ "$state" == "Deleting" ]]; then
    echo "ERROR: Resource group $RG is still being deleted. Wait until this returns false:"
    echo "  az group exists --name $RG"
    exit 1
  fi
  az group create --name "$RG" --location "$LOCATION" --only-show-errors -o none
}

wait_for_vnet() {
  local attempt
  for attempt in $(seq 1 60); do
    if az network vnet show -g "$RG" -n parcs-vnet --query name -o tsv 2>/dev/null | grep -qx 'parcs-vnet'; then
      return 0
    fi
    sleep 5
  done
  return 1
}

wait_for_nsg() {
  local attempt
  for attempt in $(seq 1 60); do
    if az network nsg show -g "$RG" -n parcs-nsg --query name -o tsv 2>/dev/null | grep -qx 'parcs-nsg'; then
      return 0
    fi
    sleep 5
  done
  return 1
}

ensure_nsg_rule() {
  local rule_name="$1"
  local priority="$2"
  local protocol="$3"
  local source_prefix="$4"
  local destination_ports="$5"

  if az network nsg rule show -g "$RG" --nsg-name parcs-nsg -n "$rule_name" >/dev/null 2>&1; then
    log "NSG rule $rule_name already exists, skipping"
    return 0
  fi

  az network nsg rule create \
    -g "$RG" \
    --nsg-name parcs-nsg \
    -n "$rule_name" \
    --priority "$priority" \
    --access Allow \
    --protocol "$protocol" \
    --direction Inbound \
    --source-address-prefixes "$source_prefix" \
    --source-port-ranges '*' \
    --destination-address-prefixes '*' \
    --destination-port-ranges "$destination_ports" \
    --only-show-errors \
    -o none
}

ensure_vnet_and_subnet() {
  # If a previous failed run left a VNet in another region, it is safer to remove it.
  local existing_location
  existing_location="$(az network vnet show -g "$RG" -n parcs-vnet --query location -o tsv 2>/dev/null || true)"
  if [[ -n "$existing_location" && "$existing_location" != "$LOCATION" ]]; then
    log "Existing parcs-vnet is in $existing_location, but selected location is $LOCATION. Recreating VNet."
    az network vnet delete -g "$RG" -n parcs-vnet --only-show-errors -o none || true
    sleep 10
  fi

  if ! az network vnet show -g "$RG" -n parcs-vnet >/dev/null 2>&1; then
    log "Creating virtual network and initial subnet"
    # Create VNet and subnet atomically. This is more reliable than creating a VNet,
    # immediately polling it, and then adding a subnet in some Azure CLI versions.
    az network vnet create \
      -g "$RG" \
      -n parcs-vnet \
      --location "$LOCATION" \
      --address-prefixes 10.10.0.0/16 \
      --subnet-name parcs-subnet \
      --subnet-prefixes 10.10.1.0/24 \
      --only-show-errors \
      -o none
  else
    log "Virtual network already exists, skipping creation"
  fi

  log "Waiting until virtual network is visible in Azure"
  if ! wait_for_vnet; then
    echo "ERROR: VNet parcs-vnet was not visible after creation."
    echo "This usually means Azure is still deleting an old resource group or the previous deployment was only partially removed."
    echo "Run: az group delete --name $RG --yes --no-wait"
    echo "Then wait until: az group exists --name $RG  # returns false"
    exit 1
  fi

  if ! az network vnet subnet show -g "$RG" --vnet-name parcs-vnet -n parcs-subnet >/dev/null 2>&1; then
    log "Creating subnet"
    az network vnet subnet create \
      -g "$RG" \
      --vnet-name parcs-vnet \
      -n parcs-subnet \
      --address-prefixes 10.10.1.0/24 \
      --only-show-errors \
      -o none
  else
    log "Subnet already exists, skipping creation"
  fi
}

ensure_nsg() {
  if ! az network nsg show -g "$RG" -n parcs-nsg >/dev/null 2>&1; then
    log "Creating NSG"
    az network nsg create \
      -g "$RG" \
      -n parcs-nsg \
      --location "$LOCATION" \
      --only-show-errors \
      -o none
  else
    log "NSG already exists, skipping creation"
  fi

  log "Waiting until NSG is visible in Azure"
  if ! wait_for_nsg; then
    echo "ERROR: NSG parcs-nsg was not visible after creation."
    echo "This is usually an Azure eventual-consistency issue or a partially deleted resource group."
    echo "Run: az group delete --name $RG --yes --no-wait"
    echo "Then wait until: az group exists --name $RG  # returns false"
    exit 1
  fi

  log "Creating/updating NSG firewall rules"
  ensure_nsg_rule allow-ssh 1000 Tcp Internet 22
  ensure_nsg_rule allow-parcs-internal 1010 '*' 10.10.0.0/16 '*'

  # Do not attach the NSG to the subnet here. In some Azure CLI versions this
  # subnet update races with VNet/subnet propagation and fails with a false
  # ResourceNotFound for parcs-vnet. Each VM NIC is created explicitly with this
  # NSG attached, which is sufficient for this lab and avoids the race.
  log "NSG rules are ready; NSG will be attached directly to each VM NIC"
}

ensure_resource_group

create_hosts_server_auto_region() {
  local loc size rc log_file

  if [[ "$AUTO_VM_SIZE" != "1" ]]; then
    ensure_vnet_and_subnet
    ensure_nsg
    create_vm hosts-server hosts-server
    return 0
  fi

  # In auto mode, do not trust list-skus as the final source of truth. It often says
  # that a size exists, while real allocation fails because of quota/capacity/policy.
  # Therefore we try to actually create hosts-server in each region, cheapest size first.
  for loc in $REGIONS; do
    LOCATION="$loc"
    log "Trying region $LOCATION"
    ensure_vnet_and_subnet
    ensure_nsg

    for size in $VM_SIZES; do
      if [[ "$size" == "auto" ]]; then
        continue
      fi
      log "Creating VM hosts-server (hosts-server) in $LOCATION with candidate size $size. This usually takes 2-5 minutes..."
      set +e
      try_az_vm_create hosts-server hosts-server "$size"
      rc=$?
      set -e
      if [[ $rc -eq 0 ]]; then
        VM_SIZE="$size"
        log "Created VM hosts-server with size $VM_SIZE in $LOCATION"
        log "Selected working Azure pair: LOCATION=$LOCATION VM_SIZE=$VM_SIZE"
        return 0
      fi

      echo "Candidate $size failed for hosts-server in $LOCATION; trying next candidate..."
      log_file="/tmp/az-vm-create-hosts-server-${size}.log"
      if [[ -f "$log_file" ]]; then
        tail -n 40 "$log_file" || true
      fi
      diagnose_latest_deployment_failure hosts-server
      cleanup_vm_artifacts hosts-server
    done

    log "No candidate VM size worked in $LOCATION"
    cleanup_network_for_region_retry
  done

  echo "ERROR: Could not create hosts-server in any candidate region with any candidate VM size."
  echo "Regions checked: $REGIONS"
  echo "Sizes checked: $VM_SIZES"
  echo "Try a known larger VM or check subscription quota, for example:"
  echo "  REGION=northeurope VM_SIZE=Standard_D2s_v5 ./scripts/deploy-azure.sh"
  echo "  az vm list-usage --location northeurope -o table"
  exit 1
}

create_hosts_server_auto_region

# Create remaining VMs in the same region. In auto mode they may still fall back to
# the next cheapest size if the selected size hits capacity during allocation.
for i in $(seq 1 "$DAEMON_COUNT"); do
  create_vm "daemon-$i" daemon
done
if [[ "$APP_ON_HOSTS" == "1" ]]; then
  log "Skipping separate app VM because APP_ON_HOSTS=1"
else
  create_vm app app
fi

log "Packing local project"
# Do not embed the archive into az vm run-command: long Base64 strings exceed
# the OS argument limit. Pack only project sources and upload the archive over SSH/SCP.
tar   --exclude='./out'   --exclude='./.git'   --exclude='./*.zip'   -czf "$ARCHIVE"   -C "$PROJECT_DIR" .

COMMON_SETUP="set -e
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update
sudo apt-get install -y openjdk-11-jdk wget make git python3
mkdir -p '$REMOTE_PARCS_DIR' '$REMOTE_PROJECT_DIR'
sudo chown -R '$ADMIN_USER:$ADMIN_USER' '$REMOTE_HOME'
"

vm_public_ip() {
  local vm="$1"
  az vm list-ip-addresses     -g "$RG"     -n "$vm"     --query "[0].virtualMachine.network.publicIpAddresses[0].ipAddress"     -o tsv
}

wait_for_ssh() {
  local ip="$1"
  local attempt
  for attempt in $(seq 1 60); do
    if ssh       -o BatchMode=yes       -o ConnectTimeout=5       -o StrictHostKeyChecking=no       -o UserKnownHostsFile=/dev/null       "$ADMIN_USER@$ip" "true" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
  done
  return 1
}

upload_project_to_vm() {
  local vm="$1"
  local ip
  ip="$(vm_public_ip "$vm")"
  if [[ -z "$ip" ]]; then
    echo "ERROR: Could not determine public IP for $vm."
    exit 1
  fi

  run_remote "$vm" "Installing base packages before project upload" "$COMMON_SETUP"

  log "Waiting for SSH on $vm ($ip)"
  if ! wait_for_ssh "$ip"; then
    echo "ERROR: SSH did not become ready on $vm ($ip)."
    exit 1
  fi

  log "Uploading project archive to $vm ($ip) with scp"
  scp     -o StrictHostKeyChecking=no     -o UserKnownHostsFile=/dev/null     "$ARCHIVE"     "$ADMIN_USER@$ip:/tmp/project.tar.gz"

  run_remote "$vm" "Extracting project files on $vm" "set -e
rm -rf '$REMOTE_PROJECT_DIR' && mkdir -p '$REMOTE_PROJECT_DIR'
tar -xzf /tmp/project.tar.gz -C '$REMOTE_PROJECT_DIR'
rm -f /tmp/project.tar.gz
chown -R '$ADMIN_USER:$ADMIN_USER' '$REMOTE_PROJECT_DIR'
ls -la '$REMOTE_PROJECT_DIR' | head
"
}

log "Copying project files to all created VMs"
upload_project_to_vm hosts-server
for i in $(seq 1 "$DAEMON_COUNT"); do
  upload_project_to_vm "daemon-$i"
done
if [[ "$APP_ON_HOSTS" != "1" ]]; then
  upload_project_to_vm app
fi

for i in $(seq 1 "$DAEMON_COUNT"); do
  run_remote "daemon-$i" "Installing Java and starting PARCS daemon" "$COMMON_SETUP
cd '$REMOTE_PARCS_DIR'
wget -q -O Daemon.jar https://github.com/lionell/labs/raw/master/parcs/Daemon/Daemon.jar
pkill -f '[j]ava -jar Daemon.jar' || true
nohup java -jar Daemon.jar > daemon.log 2>&1 < /dev/null &
sleep 2
pgrep -af 'java -jar Daemon.jar' || (echo 'Daemon failed to start'; cat daemon.log; exit 1)
"
done

log "Collecting private IP addresses of daemon VMs"
HOSTS_LIST=""
for i in $(seq 1 "$DAEMON_COUNT"); do
  IP="$(az vm list-ip-addresses -g "$RG" -n "daemon-$i" --query "[0].virtualMachine.network.privateIpAddresses[0]" -o tsv)"
  log "daemon-$i private IP: $IP; registering $WORKERS_PER_DAEMON worker slot(s) for this VM"
  for slot in $(seq 1 "$WORKERS_PER_DAEMON"); do
    HOSTS_LIST+="$IP
"
  done
done
HOSTS_ESCAPED="$(printf "%b" "$HOSTS_LIST" | sed 's/$/\\n/' | tr -d '\n')"

run_remote hosts-server "Installing Java and starting PARCS hosts-server" "$COMMON_SETUP
cd '$REMOTE_PARCS_DIR'
wget -q -O TCPHostsServer.jar https://github.com/lionell/labs/raw/master/parcs/HostsServer/TCPHostsServer.jar
printf '$HOSTS_ESCAPED' > hosts.list
cat hosts.list
pkill -f '[j]ava -jar TCPHostsServer.jar' || true
nohup java -jar TCPHostsServer.jar > hosts-server.log 2>&1 < /dev/null &
sleep 2
pgrep -af 'java -jar TCPHostsServer.jar' || (echo 'Hosts-server failed to start'; cat hosts-server.log; exit 1)
"

HOST_IP="$(az vm list-ip-addresses -g "$RG" -n hosts-server --query "[0].virtualMachine.network.privateIpAddresses[0]" -o tsv)"
log "hosts-server private IP: $HOST_IP"

APP_VM="app"
if [[ "$APP_ON_HOSTS" == "1" ]]; then
  APP_VM="hosts-server"
fi

run_remote "$APP_VM" "Configuring and building project on application VM ($APP_VM)" "$COMMON_SETUP
cd '$REMOTE_PROJECT_DIR'
mkdir -p out/runtime
echo '$HOST_IP' > out/server
echo '$HOST_IP' > out/runtime/server
printf '$HOSTS_ESCAPED' > out/runtime/hosts.list
chown -R '$ADMIN_USER:$ADMIN_USER' '$REMOTE_PROJECT_DIR'
sudo -H -u '$ADMIN_USER' bash -lc 'cd "$REMOTE_PROJECT_DIR" && make deps && make all'
chown -R '$ADMIN_USER:$ADMIN_USER' '$REMOTE_PROJECT_DIR'
"

APP_PUBLIC_IP="$(az vm list-ip-addresses -g "$RG" -n "$APP_VM" --query "[0].virtualMachine.network.publicIpAddresses[0].ipAddress" -o tsv)"

log "Deployment finished"
echo "Resource group: $RG"
echo "Hosts-server private IP: $HOST_IP"
echo "Application VM: $APP_VM"
echo "Application public IP: $APP_PUBLIC_IP"
echo "Daemon VMs: $DAEMON_COUNT"
echo "Worker slots per daemon VM: $WORKERS_PER_DAEMON"
echo "Total PARCS worker slots: $TOTAL_WORKERS"
echo "SSH: ssh $ADMIN_USER@$APP_PUBLIC_IP"
echo "Run on application VM: cd '$REMOTE_PROJECT_DIR' && make run-seq && make run-parcs WORKERS=$TOTAL_WORKERS"
echo "Destroy all resources: ./scripts/destroy-azure.sh  # or: az group delete --name $RG --yes --no-wait"
