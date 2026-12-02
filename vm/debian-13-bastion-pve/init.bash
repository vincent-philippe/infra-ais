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

export DOMAIN_NAME=${domain_name:-"BASTION01"}
export INSTANCE_ID=${instance_id:-315}

###############MENU###############

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/../_scripts/load-env.bash"

for var in BASTION_DB_PASSWORD BASTION_LDAP_HOSTNAME BASTION_LDAP_USER_BASE_DN BASTION_LDAP_GROUP_BASE_DN BASTION_LDAP_BIND_DN BASTION_LDAP_BIND_PASSWORD BASTION_TOTP_ENABLED LACTOFARM_CA_PATH; do
    if [[ -z "${!var}" ]]; then
        echo "[error] $var must be set in .env"
        exit 1
    fi
done

if [[ ! -f "$LACTOFARM_CA_PATH" ]]; then
    echo "[error] certificat de l'autorité introuvable : $LACTOFARM_CA_PATH"
    exit 1
fi

if qm status "$INSTANCE_ID" &>/dev/null; then
    echo "[pve] La VM '$INSTANCE_ID' existe déjà, abandon."
    exit 1
fi

export BASTION_COMPOSE BASTION_ENV BASTION_NGINX BASTION_CA
BASTION_COMPOSE="$(base64 -w0 "$DIR/conf/docker-compose.yml")"
BASTION_NGINX="$(base64 -w0 "$DIR/conf/nginx.conf")"
BASTION_CA="$(base64 -w0 "$LACTOFARM_CA_PATH")"
BASTION_ENV="$(envsubst '${BASTION_DB_PASSWORD} ${BASTION_LDAP_HOSTNAME} ${BASTION_LDAP_USER_BASE_DN} ${BASTION_LDAP_GROUP_BASE_DN} ${BASTION_LDAP_BIND_DN} ${BASTION_LDAP_BIND_PASSWORD} ${BASTION_TOTP_ENABLED}' < "$DIR/conf/guacamole.env" | base64 -w0)"

envsubst '${AUTHORIZED_KEY} ${CONSOLE_ADMIN_PASSWORD} ${BASTION_COMPOSE} ${BASTION_ENV} ${BASTION_NGINX} ${BASTION_CA}' \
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
  "/var/lib/vz/images/$DOMAIN_NAME-debian-13-generic-amd64.qcow2" 20G

qm create "$INSTANCE_ID" \
  --name "$DOMAIN_NAME" \
  --pool LAB \
  --ostype l26 \
  --cpu host \
  --cores 2 \
  --memory 3072 \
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
qm set "$INSTANCE_ID" --scsi1 local-lvm:30
qm set "$INSTANCE_ID" --ide2 local-lvm:cloudinit
qm set "$INSTANCE_ID" --cicustom "user=local:snippets/$INSTANCE_ID-user-data.yml,network=local:snippets/$INSTANCE_ID-network-data.yml"

# network and interface
qm set "$INSTANCE_ID" --net0 virtio=BC:24:11:31:50:30,bridge=vmbr1,tag=30

qm start "$INSTANCE_ID"
