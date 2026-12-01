#!/bin/sh
# 给互通测试生成一套一次性的证书：CA、网关（vpn.test，EC P-256）、客户端（RSA 2048，打成 .p12）。
# 用法：make-pki.sh <输出目录>。已经有就不重来。
set -eu
out="$1"
[ -f "$out/client.p12" ] && exit 0
mkdir -p "$out"
cd "$out"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 3650 \
  -subj "/CN=uIPSec Test CA" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout server.key -out server.csr -subj "/CN=vpn.test" 2>/dev/null
printf 'subjectAltName=DNS:vpn.test\nextendedKeyUsage=serverAuth,1.3.6.1.5.5.8.2.2\nkeyUsage=critical,digitalSignature\n' > server.ext
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 3650 -extfile server.ext 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout client.key -out client.csr -subj "/O=uTerm Test/CN=client-cert" 2>/dev/null
printf 'subjectAltName=email:client-cert@test\nextendedKeyUsage=clientAuth\nkeyUsage=critical,digitalSignature\n' > client.ext
openssl x509 -req -in client.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out client.pem -days 3650 -extfile client.ext 2>/dev/null
openssl pkcs12 -export -inkey client.key -in client.pem -certfile ca.pem -out client.p12 -passout pass:p12-pass
openssl x509 -in ca.pem -outform DER -out ca.der
openssl pkcs8 -topk8 -nocrypt -in server.key -out server.pk8.pem
