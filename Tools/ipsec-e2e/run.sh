#!/bin/sh
# 起 strongSwan 网关 + 内网 sshd，跑 UIPSecKit 的互通用例，收尾时拆掉容器。
# 用法：Tools/ipsec-e2e/run.sh [swift test 的额外参数]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
export UIPSEC_IKE_PORT="${UIPSEC_IKE_PORT:-15500}" UIPSEC_NATT_PORT="${UIPSEC_NATT_PORT:-14500}"
compose() { docker compose -f "$here/compose.yaml" "$@"; }
"$here/make-pki.sh" "$here/.pki"
trap 'compose down -t 1 >/dev/null 2>&1 || true' EXIT
compose up -d --build --wait 2>&1 | tail -3
for _ in $(seq 1 50); do
  compose logs gateway 2>/dev/null | grep -q "successfully loaded 6 connections" && break
  sleep 0.2
done
cd "$root"
UIPSEC_E2E_PKI="$here/.pki" UIPSEC_E2E_HOST=127.0.0.1 UIPSEC_E2E_COMPOSE="$here/compose.yaml" UIPSEC_E2E_IKE_PORT="$UIPSEC_IKE_PORT" UIPSEC_E2E_NATT_PORT="$UIPSEC_NATT_PORT" \
  swift test --filter IPSecInteropTests "$@"
