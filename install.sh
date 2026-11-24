#!/bin/bash
# install.sh —— 把 certhub 装到本机（幂等，可重复执行）
#
#   sudo ./install.sh                  # 默认服务账号 certhub
#   sudo CER_USER=$USER ./install.sh   # 想用现有账号跑
set -euo pipefail

CER_USER="${CER_USER:-certhub}"
BIN=/usr/local/bin/certhub
ETC=/etc/certhub
LIB=/var/lib/certhub
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "== 1/6 检查依赖"
command -v python3 >/dev/null || { echo "缺少 python3"; exit 1; }
python3 -c 'import tomllib' 2>/dev/null || { echo "需要 python 3.11+（tomllib）"; exit 1; }
command -v openssl >/dev/null || { echo "缺少 openssl"; exit 1; }
[ -x /opt/acme.sh/acme.sh ] || echo "!! 未发现 /opt/acme.sh/acme.sh，先 git clone acme.sh 到 /opt/acme.sh"

echo "== 2/6 服务账号"
if ! id -u "$CER_USER" >/dev/null 2>&1; then
  echo "   创建系统账号 $CER_USER"
  useradd --system --create-home --home-dir "$LIB" --shell /usr/sbin/nologin "$CER_USER"
fi

echo "== 3/6 目录"
install -d -o "$CER_USER" -g "$CER_USER" -m 0755 "$LIB" "$LIB"/{acme,staging,versions,backup}
install -d -o "$CER_USER" -g "$CER_USER" -m 0700 "$ETC"

echo "== 4/6 程序与配置"
install -o root -g root -m 0755 "$HERE/certhub" "$BIN"
[ -f "$ETC/domains.toml" ] || install -o "$CER_USER" -g "$CER_USER" -m 0644 "$HERE/examples/domains.example.toml" "$ETC/domains.toml"
if [ ! -f "$ETC/secrets.toml" ]; then
  install -o "$CER_USER" -g "$CER_USER" -m 0600 "$HERE/examples/secrets.example.toml" "$ETC/secrets.toml"
  echo "   !! 请立刻编辑 $ETC/secrets.toml 填入真实凭据"
fi

echo "== 5/6 systemd 单元"
sed "s/^User=.*/User=$CER_USER/; s/^Group=.*/Group=$CER_USER/" "$HERE/systemd/certhub.service" > /etc/systemd/system/certhub.service
install -o root -g root -m 0644 "$HERE/systemd/certhub.timer" /etc/systemd/system/certhub.timer
systemctl daemon-reload

echo "== 6/6 自检"
sudo -u "$CER_USER" "$BIN" list || true
echo
echo "完成。下一步："
echo "  sudo -u $CER_USER $BIN probe      # 看各端口实际证书"
echo "  sudo -u $CER_USER $BIN mail-test  # 发测试信"
echo "  systemctl enable --now certhub.timer"
