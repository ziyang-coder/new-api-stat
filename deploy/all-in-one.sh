#!/usr/bin/env bash
# =============================================================================
# 一体化部署：同一个 docker compose 里同时跑 frontend(nginx) + backend(Spring Boot)
#
# 前端 nginx 会把 /new-api-stat-api 反向代理到 backend 容器，浏览器只访问一个地址，
# 前后端同源，因此不需要配置 CORS，Cookie 也无需跨站设置。
#
# 用法：
#   ./deploy/all-in-one.sh              # 构建并启动（后台运行）
#   ./deploy/all-in-one.sh --logs       # 启动后持续跟踪日志
#   ./deploy/all-in-one.sh --down       # 停止并移除容器
#
# 前置条件：已在本目录（项目根）执行过 cp .env.example .env 并填好数据库连接三项。
# 若 .env 不存在，脚本会给出提示并退出。
# =============================================================================
set -euo pipefail

# 切到项目根目录（脚本所在目录的上一层），保证 compose 能找到 compose.yaml
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

COMPOSE_FILE="compose.yaml"

log()  { printf '\033[1;34m[info]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[err ]\033[0m %s\n' "$*" >&2; }

# ---- 参数解析 ----
ACTION="up"
FOLLOW_LOGS=0
for arg in "$@"; do
  case "${arg}" in
    --down)   ACTION="down" ;;
    --logs)   FOLLOW_LOGS=1 ;;
    -h|--help)
      sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) err "未知参数：${arg}（可用 --logs / --down / --help）"; exit 2 ;;
  esac
done

# ---- 环境检查 ----
if ! command -v docker >/dev/null 2>&1; then
  err "未找到 docker 命令，请先安装 Docker。"
  exit 1
fi

# docker compose（v2 插件）优先，回退到 docker-compose v1
if docker compose version >/dev/null 2>&1; then
  DC=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  DC=(docker-compose)
else
  err "未找到 docker compose / docker-compose，请安装 Docker Compose v2。"
  exit 1
fi

if [[ ! -f "${COMPOSE_FILE}" ]]; then
  err "当前目录找不到 ${COMPOSE_FILE}（当前：${ROOT_DIR}）"
  exit 1
fi

if [[ "${ACTION}" == "down" ]]; then
  log "停止并移除容器（数据卷不涉及，本服务无持久化数据）"
  "${DC[@]}" -f "${COMPOSE_FILE}" down
  log "已停止。"
  exit 0
fi

# ---- 校验 .env ----
if [[ ! -f .env ]]; then
  warn "未找到 .env，正在从 .env.example 复制一份模板……"
  if [[ -f .env.example ]]; then
    cp .env.example .env
  else
    err "也没有 .env.example，无法生成配置。请手动创建 .env。"
    exit 1
  fi
  err "请先编辑 ${ROOT_DIR}/.env，至少填写 DB_URL / DB_USERNAME / DB_PASSWORD，然后重新运行本脚本。"
  exit 1
fi

# 校验必填项非空
missing=0
for key in DB_URL DB_USERNAME DB_PASSWORD; do
  # 只取未注释的行；允许值为空但会视为未配置
  value="$(grep -E "^[[:space:]]*${key}=" .env | tail -n1 | cut -d= -f2- || true)"
  if [[ -z "${value}" ]]; then
    err ".env 中的 ${key} 未填写"
    missing=1
  fi
done
if [[ ${missing} -ne 0 ]]; then
  err "请补全 ${ROOT_DIR}/.env 后重试（可参考 .env.example 的注释说明）。"
  exit 1
fi

# ---- 构建并启动 ----
log "使用 ${COMPOSE_FILE} 构建镜像（首次构建需拉取 Maven 依赖与 npm 包，耗时较长）……"
"${DC[@]}" -f "${COMPOSE_FILE}" up -d --build

# ---- 等待后端就绪 ----
WEB_PORT="$(grep -E '^[[:space:]]*WEB_PORT=' .env | tail -n1 | cut -d= -f2- || true)"
WEB_PORT="${WEB_PORT:-8080}"

log "等待服务就绪……"
ready=0
for i in $(seq 1 60); do
  # 通过前端 nginx 探后端健康检查；容器名固定为 new-api-stat-web
  if curl -fsS "http://127.0.0.1:${WEB_PORT}/new-api-stat-api/actuator/health" 2>/dev/null | grep -q '"status":"UP"'; then
    ready=1
    break
  fi
  sleep 2
done

if [[ ${ready} -eq 1 ]]; then
  log "部署完成，访问地址： http://<服务器IP>:${WEB_PORT}/new-api-stat/"
else
  warn "健康检查在 120 秒内未通过，请执行下面的命令查看日志排查："
  warn "  ${DC[*]} -f ${COMPOSE_FILE} logs --tail=100"
fi

if [[ ${FOLLOW_LOGS} -eq 1 ]]; then
  "${DC[@]}" -f "${COMPOSE_FILE}" logs -f
fi
