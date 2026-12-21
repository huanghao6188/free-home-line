#!/usr/bin/env bash
# One-click URnetwork screening and binding helper.
# Secrets stay in scripts/creds.json (mode 600) and are ignored by git.
set -Eeuo pipefail

HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
CREDS="$HERE/creds.json"
TEMPLATE="$HERE/creds-template.json"
PYTHON_BIN="${PYTHON_BIN:-python3}"
REPLACE_EXISTING=0
SKIP_IPPURE=0

usage() {
  cat <<'USAGE'
用法：
  ./bootstrap_bind.sh [选项]

选项：
  --replace-existing  允许重新绑定已有 winner（默认发现已有 winner 时停止）
  --skip-ippure       跳过 IPPure 检查（不推荐，会降低筛选完整性）
  -h, --help          显示帮助

说明：
  首次运行会在终端隐藏输入 URnetwork API Key 或 auth_code，并创建
  scripts/creds.json。脚本不会打印或提交密钥。
USAGE
}

while (($#)); do
  case "$1" in
    --replace-existing) REPLACE_EXISTING=1 ;;
    --skip-ippure) SKIP_IPPURE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知选项：$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

command -v "$PYTHON_BIN" >/dev/null 2>&1 || { echo "缺少 Python 3" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "缺少 curl" >&2; exit 1; }
[[ -f "$TEMPLATE" ]] || { echo "找不到模板：$TEMPLATE" >&2; exit 1; }

umask 077
if [[ ! -e "$CREDS" ]]; then
  cp "$TEMPLATE" "$CREDS"
  chmod 600 "$CREDS"
  echo "已创建 $CREDS"
fi
chmod 600 "$CREDS"

# Initialize or migrate credentials without ever echoing secret values.
"$PYTHON_BIN" - "$CREDS" <<'PY'
import getpass
import json
import os
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    data = json.load(f)

# The public template historically used api_key, while screen.py accepts urn_key.
# Migrate locally so old files work with the current pipeline.
if not data.get("urn_key") and data.get("api_key"):
    data["urn_key"] = data["api_key"]

placeholder_values = {
    "URnetwork API key（或用 urn_key 键名，脚本两种都认）",
    "URnetwork API key",
    "YOUR_API_KEY",
}
for key in ("api_key", "urn_key", "auth_code"):
    if data.get(key) in placeholder_values:
        data.pop(key, None)

if not data.get("urn_key") and not data.get("jwt") and not data.get("auth_code"):
    print("请输入 URnetwork API Key（通常以 urn_ 开头）；输入不会回显。")
    value = getpass.getpass("API Key: ").strip()
    if not value:
        raise SystemExit("未提供 API Key，已停止。")
    data["urn_key"] = value

with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
os.chmod(path, 0o600)
PY

# Do not silently replace a currently bound exit.
if [[ "$REPLACE_EXISTING" != 1 ]]; then
  if "$PYTHON_BIN" - "$CREDS" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    winner = json.load(f).get("winner")
raise SystemExit(0 if isinstance(winner, dict) and winner.get("provider_client_id") else 1)
PY
  then
    echo "creds.json 已有 winner；为避免误换现役出口，脚本停止。" >&2
    echo "如确认要重新绑定，请重新运行并添加 --replace-existing。" >&2
    exit 3
  fi
fi

cd "$HERE"
echo "[1/5] 验证 URnetwork 凭据"
"$PYTHON_BIN" screen.py setup

echo "[2/5] 枚举候选出口"
"$PYTHON_BIN" screen.py enum

echo "[3/5] 执行住宅属性与信誉筛选"
"$PYTHON_BIN" screen.py screen

if [[ "$SKIP_IPPURE" == 1 ]]; then
  echo "[4/5] 已按参数跳过 IPPure 检查（不推荐）"
else
  echo "[4/5] 执行 IPPure 检查"
  "$PYTHON_BIN" ippure_test.py
fi

echo "[5/5] 稳定性复测、测速并绑定 winner"
"$PYTHON_BIN" screen.py finalize

chmod 600 "$CREDS"
echo
echo "完成。winner 已写入 scripts/creds.json，客户端配置写入 scripts/out/。"
echo "请检查 screen-results.json 和 out/ 中的结果；不要上传 creds.json。"
