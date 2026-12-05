#!/bin/sh
# 渲染 nginx 配置模板：只替换 BACKEND_UPSTREAM，保留 $host / $remote_addr 等 nginx 变量。
# 由 nginx 官方镜像的 /docker-entrypoint.sh 在启动 nginx 之前自动执行本目录下的 .sh 脚本。
set -eu

TEMPLATE_FILE="${TEMPLATE_FILE:-/opt/new-api-stat/nginx.conf.template}"
TARGET_FILE="/etc/nginx/conf.d/default.conf"

if [ ! -f "${TEMPLATE_FILE}" ]; then
    echo "[render-nginx-conf] 未找到模板 ${TEMPLATE_FILE}，跳过渲染" >&2
    exit 0
fi

if [ -z "${BACKEND_UPSTREAM:-}" ]; then
    echo "[render-nginx-conf] 错误：环境变量 BACKEND_UPSTREAM 未设置" >&2
    echo "  例：-e BACKEND_UPSTREAM=http://10.0.0.12:8082" >&2
    exit 1
fi

mkdir -p /etc/nginx/conf.d
envsubst '${BACKEND_UPSTREAM}' < "${TEMPLATE_FILE}" > "${TARGET_FILE}"
echo "[render-nginx-conf] 已生成 ${TARGET_FILE}，后端地址：${BACKEND_UPSTREAM}"
