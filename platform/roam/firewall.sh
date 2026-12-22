# Prima che Roam parta: dal pod si esce solo verso Internet, il DNS e il Gateway del modello.
# PC, LAN, tailnet, registry e API di Kubernetes restano irraggiungibili. Gli agenti non possono toglierlo: non hanno NET_ADMIN.
set -eu
GW=$(getent ahostsv4 envoy-llm-eg-c6d0e685.envoy-gateway-system.svc.cluster.local | awk 'NR==1{print $1}')
DNS=$(awk '/^nameserver/{print $2; exit}' /etc/resolv.conf)
[ -n "$GW" ] && [ -n "$DNS" ]
/usr/sbin/nft -f - <<NFT
table inet roam
delete table inet roam
table inet roam {
  chain out {
    type filter hook output priority 0; policy drop;
    oifname "lo" accept
    ct state established,related accept
    ip daddr $DNS udp dport 53 accept
    ip daddr $DNS tcp dport 53 accept
    ip daddr $GW tcp dport 80 accept
    ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } reject
    meta nfproto ipv4 accept
    reject
  }
}
NFT
chown 1000:1000 /home/node
chmod 750 /home/node
