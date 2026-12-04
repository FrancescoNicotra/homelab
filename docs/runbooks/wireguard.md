# WireGuard

Native `wg-quick@wg0` on the host, configured by `ansible/roles/wireguard`.
Server key and peers: `ansible/group_vars/homehub/wireguard.sops.yml`.

## Symptoms and checks

| Check | Command (on the server) | Healthy |
| --- | --- | --- |
| Service | `systemctl status wg-quick@wg0` | `active (exited)` |
| Peers and handshakes | `sudo wg show wg0` | `latest handshake` under 2 minutes for a connected device |
| Port | `sudo ss -ulpn 'sport = :51820'` | one socket, no owning process |
| Forwarding and NAT | `sysctl net.ipv4.ip_forward`, `sudo iptables -t nat -S POSTROUTING \| grep 10.8.0.0` | `1`, one MASQUERADE rule |
| Firewall | `sudo ufw status verbose \| grep -i -e 51820 -e wg0` | 51820/udp allowed, route rule on `wg0` |

A device that connects but has no internet: check forwarding and NAT.
A device that connects but opens nothing: clients use the server as DNS, so check that UFW allows 53 from the VPN subnet (`grep 'IN=wg0' /var/log/ufw.log`). This was the one incident of the 2026-12-04 migration.
A device with no handshake at all: check the router forward of 51820/udp and the public endpoint in the client config.

## Revoke a device

1. `sops ansible/group_vars/homehub/wireguard.sops.yml`, set the peer's `enabled: false` (or delete it).
2. `ansible-playbook site.yml --tags wireguard -K`. The reload applies peer changes without dropping the other tunnels.

## Roll back to wg-easy (migration of 2026-12)

The wg-easy data volume was kept, so the old setup comes back as it was:

```bash
sudo systemctl disable --now wg-quick@wg0
cd ~/wg-easy && sudo docker compose up -d
```

Then re-add the legacy UFW rules from the git history of `roles/hardening/defaults/main.yml` if SSH over the VPN is needed.
