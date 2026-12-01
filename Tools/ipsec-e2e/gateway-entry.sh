#!/bin/sh
# 内网口（连着 sshd 的那张）地址，DNS 只在内网给 sshd.corp.test 一个名字。
set -e
INNER_IP="${INNER_IP:-172.30.0.2}"
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true  # compose 里已经设了
# 容器重启时文件系统还在：清掉上一轮的 socket / pid，规则不重复加。
rm -f /var/run/charon.vici /var/run/charon.pid /var/run/dnsmasq/dnsmasq.pid
iptables -t nat -C POSTROUTING -s 10.99.0.0/24 -j MASQUERADE 2>/dev/null \
  || iptables -t nat -A POSTROUTING -s 10.99.0.0/24 -j MASQUERADE
cat > /etc/dnsmasq.d/uipsec.conf <<CONF
listen-address=$INNER_IP
bind-interfaces
no-resolv
address=/sshd.corp.test/${SSHD_IP:-172.30.0.10}
CONF
dnsmasq --conf-file=/etc/dnsmasq.d/uipsec.conf
# 内核不给 xfrm（例如没有 NET_ADMIN）就改用 strongSwan 自己的用户态 ESP。
if [ "${USE_LIBIPSEC:-0}" = 1 ]; then
  sed -i 's/load = yes/load = no/' /etc/strongswan.d/charon/kernel-netlink.conf || true
  sed -i 's/load = no/load = yes/' /etc/strongswan.d/charon/kernel-libipsec.conf || true
fi
# 证书（run.sh 先生成在 .pki/，挂到 /pki）。
if [ -f /pki/server.pem ]; then
  cp /pki/ca.pem /etc/swanctl/x509ca/ca.pem
  cp /pki/server.pem /etc/swanctl/x509/server.pem
  cp /pki/server.pk8.pem /etc/swanctl/private/server.pem
fi
# 测试里要用 Aggressive Mode + PSK（Cisco 客户端的老做法），strongSwan 作响应方默认拒绝。
cat > /etc/strongswan.d/zz-uipsec.conf <<CONF
charon {
  i_dont_care_about_security_and_use_aggressive_mode_psk = yes
  # 日志逐行写出：不然容器日志成块到，读不到最近的几行。
  filelog {
    stdout {
      default = 1
      ike = 2
      flush_line = yes
    }
  }
}
CONF
/usr/lib/ipsec/charon &
for i in $(seq 1 50); do [ -S /var/run/charon.vici ] && break; sleep 0.2; done
swanctl --load-all
wait
