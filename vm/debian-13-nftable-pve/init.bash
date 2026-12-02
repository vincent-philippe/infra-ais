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
        --help) echo "Usage: $0 --instance-id <id> --domain-name <name> --ip-address <ip>"; exit 0 ;;
        *) echo "Unknown option $1"; exit 1 ;;
    esac
done

export DOMAIN_NAME=${domain_name:-"debian-1"}
export INSTANCE_ID=${instance_id:-$DOMAIN_NAME}

###############MENU###############

# base directory to load user/meta data
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/../_scripts/load-env.bash"

source "$DIR/../_scripts/boot-cloud-init.bash"

if virsh dominfo "$DOMAIN_NAME" &>/dev/null; then
    echo "[virt] Le domaine '$DOMAIN_NAME' est déjà défini dans virsh, abandon."
    exit 1
fi

if [[ ! -f /var/lib/vz/images/debian-13-generic-amd64.qcow2 ]]; then
    echo "[virt] need to download debian qemu disk"
    curl -L -o /var/lib/vz/images/debian-13-generic-amd64.qcow2/debian-13-generic-amd64.qcow2 https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2
fi

echo "[virt] creating the disk for this vm based on debian 13"

sudo qemu-img create -f qcow2 -F qcow2 \
  -b /var/lib/vz/images/debian-13-generic-amd64.qcow2 \
  "/var/lib/vz/images/$DOMAIN_NAME-debian-13-generic-amd64.qcow2" 10G

qm create 311 \
  --name $DOMAIN_NAME \
  --ostype l26 \
  --memory 1024 \
  --balloon 1024

# link the disk
qm importdisk 311 \
 /var/lib/vz/images/311/-debian-13-generic-amd64.qcow2 \
 local-lvm

# set disk on the correct device
qm set 311 --scsi0 local-lvm:vm-311-disk-0

# network and interface
qm set 311 --net0 virtio,bridge=vmbr1


