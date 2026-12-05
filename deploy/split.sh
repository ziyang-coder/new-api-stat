#!/usr/bin/env bash
# =============================================================================
# 前后端【分开部署】脚本
#
# 支持三种拓扑：
#   同机分离    两个容器在同一台机器（同一 compose，但服务独立）
#   跨机        前端在一台、后端在另一台（各跑各的 compose）
#   只部署其一  只拉起 backend 或只拉起 frontend
#
# 用法（在【项目根目录】执行）：
#   ./deploy/split.sh both                          # 同机分离：同时构建并启动前后端
#   ./deploy/split.sh backend                       # 只部署后端（本机）
#   ./deploy/split.sh frontend --backend-url http://10.0.0.12:8082
#                                                   # 只部署前端，指向另一台机器上的后端
#   ./deploy/split.sh logs                          # 跟踪日志
#   ./deploy/split.sh down                          # 停止并移除
#
#   跨机完整流程示例：
#     后端机器： ./deploy/split.sh backend
#     前端机器： ./deploy/split.sh frontend --backend-url http://<后端IP>:8082
#
# 说明：
#   - 后端必须能拿到数据库配置：从根目录 .env 读取 DB_URL / DB_USERNAME / DB_PASSWORD
#   - 前端不连数据库；它只需要知道后端地址（--backend-url）
#   - 修改后端地址后只需重启前端容器，无需重新构建
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

COMPOSE_BACKEND="deploy/docker-compose.backend.yaml"
COMPOSE_FRONTEND="deploy/docker-compose.frontend.yaml"
COMPOSE_SPLIT="deploy/docker-compose.split.yaml"

log()  { printf '\033[1;34m[info]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[err ]\033[0m %s\n' "$*" >&2; }
usage() { sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

# ---- 依赖检查 ----
if ! command -v docker >/dev/null 2>&1; then
  err "未找到 docker 命令。"; exit 1
fi
# deploy/ 下的 compose 文件默认以自身目录为基准寻找 .env，
# 这里统一用 --env-file 指向仓库根的 .env，保证后端能读到数据库配置。
if docker compose version >/dev/null 2>&1; then
  DC=(docker compose --env-file "${ROOT_DIR}/.env")
elif command -v docker-compose >/dev/null 2>&1; then
  DC=(docker-compose --env-file "${ROOT_DIR}/.env")
else
  err "未找到 docker compose / docker-compose。"; exit 1
fi

# ---- 参数解析 ----
TARGET=""
BACKEND_URL="${BACKEND_UPSTREAM:-}"
FOLLOW=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    both|backend|frontend|logs|down) TARGET="$1"; shift ;;
    --backend-url) BACKEND_URL="${2:-}"; shift 2 ;;
    --backend-url=*) BACKEND_URL="${1#*=}"; shift ;;
    --logs) FOLLOW=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "未知参数：$1"; usage; exit 2 ;;
  esac
done

if [[ -z "${TARGET}" ]]; then
  err "缺少动作，可选：both | backend | frontend | logs | down"
  usage
  exit 2
fi

# ---- 通用：.env 检查（后端需要）----
check_env_for_backend() {
  if [[ ! -f .env ]]; then
    if [[ -f .env.example ]]; then
      cp .env.example .env
      err "已生成 .env 模板，请先填写 DB_URL / DB_USERNAME / DB_PASSWORD 后重试。"
    else
      err "缺少 .env，且没有 .env.example。"
    fi
    exit 1
  fi
  local missing=0 key value
  for key in DB_URL DB_USERNAME DB_PASSWORD; do
    value="$(grep -E "^[[:space:]]*${key}=" .env | tail -n1 | cut -d= -f2- || true)"
    if [[ -z "${value}" ]]; then
      err ".env 中的 ${key} 未填写"; missing=1
    fi
  done
  [[ ${missing} -eq 0 ]] || { err "请补全 .env 后重试。"; exit 1; }
}

# ---- 校验后端地址形态 ----
require_backend_url() {
  if [[ -z "${BACKEND_URL}" ]]; then
    err "前端部署需要后端地址。请用 --backend-url 指定，或在环境中设置 BACKEND_UPSTREAM。"
    err "  例：./deploy/split.sh frontend --backend-url http://10.0.0.12:8082"
    exit 1
  fi
  if [[ ! "${BACKEND_URL}" =~ ^https?://[^/]+ ]]; then
    err "后端地址格式不对：${BACKEND_URL}（需形如 http://10.0.0.12:8082）"
    exit 1
  fi
}

wait_health() {
  local url="$1" label="$2" i
  for i in $(seq 1 60); do
    if curl -fsS "${url}" 2>/dev/null | grep -q '"status":"UP"'; then
      log "${label} 已就绪"
      return 0
    fi
    sleep 2
  done
  warn "${label} 健康检查超时，请查看日志排查"
  return 1
}

case "${TARGET}" in
  both)
    check_env_for_backend
    log "同机分离部署：构建并启动 backend + frontend"
    "${DC[@]}" -f "${COMPOSE_SPLIT}" up -d --build
    WEB_PORT="$(grep -E '^[[:space:]]*WEB_PORT=' .env | tail -n1 | cut -d= -f2- || true)"
    WEB_PORT="${WEB_PORT:-8080}"
    wait_health "http://127.0.0.1:${WEB_PORT}/new-api-stat-api/actuator/health" "前后端" || true
    log "访问地址： http://<本机IP>:${WEB_PORT}/new-api-stat/"
    ;;

  backend)
    check_env_for_backend
    log "只部署后端（端口由 BACKEND_PORT 控制，默认 8082）"
    "${DC[@]}" -f "${COMPOSE_BACKEND}" up -d --build
    BACKEND_PORT="$(grep -E '^[[:space:]]*BACKEND_PORT=' .env | tail -n1 | cut -d= -f2- || true)"
    BACKEND_PORT="${BACKEND_PORT:-8082}"
    wait_health "http://127.0.0.1:${BACKEND_PORT}/new-api-stat-api/actuator/health" "后端" || true
    warn "请确认防火墙放行 ${BACKEND_PORT}，前端所在机器需要能访问此端口。"
    log "后端健康检查： http://<本机IP>:${BACKEND_PORT}/new-api-stat-api/actuator/health"
    ;;

  frontend)
    require_backend_url
    log "只部署前端，后端地址： ${BACKEND_URL}"
    # 后端可能在另一台机器上，前端容器无需等 healthcheck，只在日志里提示连通性
    BACKEND_UPSTREAM="${BACKEND_URL}" \
      "${DC[@]}" -f "${COMPOSE_FRONTEND}" up -d --build
    WEB_PORT="$(grep -E '^[[:space:]]*WEB_PORT=' .env 2>/dev/null | tail -n1 | cut -d= -f2- || true)"
    WEB_PORT="${WEB_PORT:-8080}"
    log "访问地址： http://<本机IP>:${WEB_PORT}/new-api-stat/"
    if curl -fsS --max-time 5 "${BACKEND_URL}/new-api-stat-api/actuator/health" >/dev/null 2>&1; then
      log "后端连通性检查通过：${BACKEND_URL}"
    else
      warn "从本机访问后端失败：${BACKEND_URL}/new-api-stat-api/actuator/health"
      warn "请确认后端已启动、端口放行、且地址可达（可先 curl 验证）。"
    fi
    ;;

  logs)
    log "跟踪日志（同机分离编排）"
    "${DC[@]}" -f "${COMPOSE_SPLIT}" logs -f
    ;;

  down)
    log "停止并移除前后端容器"
    "${DC[@]}" -f "${COMPOSE_SPLIT}" down 2>/dev/null || true
    "${DC[@]}" -f "${COMPOSE_BACKEND}" down 2>/dev/null || true
    "${DC[@]}" -f "${COMPOSE_FRONTEND}" down 2>/dev/null || true
    log "已停止。"
    ;;
esac
