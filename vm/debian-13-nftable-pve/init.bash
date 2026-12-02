#!/bin/bash
set -e
if [[ $EUID -ne 0 ]]; then
    echo "Ce script doit être lancé en root"
    exit 1
fi

###############MENU###############
while [[ $# -gt 0 ]]; do
    case $1 in
        --instance-id) instance_id="$2"; shift 2 ;;
        --domain-name) domain_name="$2";  shift 2 ;;
        --help) echo "Usage: $0 --instance-id <vmid> --domain-name <name>"; exit 0 ;;
        *) echo "Unknown option $1"; exit 1 ;;
    esac
done

export DOMAIN_NAME=${domain_name:-"FW-ITOT01"}
export INSTANCE_ID=${instance_id:-311}

###############MENU###############

# base directory to load user/meta data
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/../_scripts/load-env.bash"

if qm status "$INSTANCE_ID" &>/dev/null; then
    echo "[pve] La VM '$INSTANCE_ID' existe déjà, abandon."
    exit 1
fi

export FW_ITOT01_NFTABLE_CONF
FW_ITOT01_NFTABLE_CONF="$(base64 -w0 "$DIR/conf/nftables.conf")"

envsubst '${AUTHORIZED_KEY} ${CONSOLE_ADMIN_PASSWORD} ${FW_ITOT01_NFTABLE_CONF}' \
  < "$DIR/user-data.yml" > "/var/lib/vz/snippets/$INSTANCE_ID-user-data.yml"
cp "$DIR/network-data.yml" "/var/lib/vz/snippets/$INSTANCE_ID-network-data.yml"
chmod 600 "/var/lib/vz/snippets/$INSTANCE_ID-user-data.yml"

if [[ ! -f /var/lib/vz/images/debian-13-generic-amd64.qcow2 ]]; then
    echo "[virt] need to download debian qemu disk"
    curl -L -o /var/lib/vz/images/debian-13-generic-amd64.qcow2 https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
fi

echo "[virt] creating the disk for this vm based on debian 13"

qemu-img create -f qcow2 -F qcow2 \
  -b /var/lib/vz/images/debian-13-generic-amd64.qcow2 \
  "/var/lib/vz/images/$DOMAIN_NAME-debian-13-generic-amd64.qcow2" 10G

qm create "$INSTANCE_ID" \
  --name "$DOMAIN_NAME" \
  --pool LAB \
  --ostype l26 \
  --cpu host \
  --cores 1 \
  --memory 1024 \
  --balloon 0 \
  --scsihw virtio-scsi-single \
  --serial0 socket \
  --vga serial0 \
  --agent enabled=1

# link the disk
qm importdisk "$INSTANCE_ID" \
 "/var/lib/vz/images/$DOMAIN_NAME-debian-13-generic-amd64.qcow2" \
 local-lvm

# set disk on the correct device
qm set "$INSTANCE_ID" --scsi0 "local-lvm:vm-$INSTANCE_ID-disk-0" --boot order=scsi0
qm set "$INSTANCE_ID" --ide2 local-lvm:cloudinit
qm set "$INSTANCE_ID" --cicustom "user=local:snippets/$INSTANCE_ID-user-data.yml,network=local:snippets/$INSTANCE_ID-network-data.yml"

# network and interface
qm set "$INSTANCE_ID" \
  --net0 virtio=BC:24:11:31:10:99,bridge=vmbr1,tag=99 \
  --net1 virtio=BC:24:11:31:11:50,bridge=vmbr1,tag=150 \
  --net2 virtio=BC:24:11:31:11:20,bridge=vmbr1,tag=120 \
  --net3 virtio=BC:24:11:31:11:30,bridge=vmbr1,tag=130

qm start "$INSTANCE_ID"
