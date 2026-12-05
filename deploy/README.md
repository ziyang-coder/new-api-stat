# 部署脚本

两种部署方式，任选其一。所有命令都在**项目根目录**执行。

## 方式一：前后端一起部署（推荐）

前端 nginx 反代后端，浏览器只访问一个地址，同源，无需配置 CORS。

```bash
cp .env.example .env
vi .env                     # 填 DB_URL / DB_USERNAME / DB_PASSWORD
./deploy/all-in-one.sh
```

- 默认访问 `http://<服务器IP>:8080/new-api-stat/`
- `./deploy/all-in-one.sh --logs` 启动后跟踪日志
- `./deploy/all-in-one.sh --down` 停止

文件：根目录 `compose.yaml` + `backend/Dockerfile.compose` + `frontend/Dockerfile`。

## 方式二：前后端分开部署

后端与前端可分别部署在**不同机器**，也可在同一台机器上作为两个独立服务。
前端镜像的后端地址在**容器启动时**由 `BACKEND_UPSTREAM` 注入，改地址只需重启前端，无需重新构建。

### 2.1 同机分离

```bash
cp .env.example .env && vi .env
./deploy/split.sh both
```

### 2.2 跨机部署

```bash
# 后端机器
cp .env.example .env && vi .env
./deploy/split.sh backend
# 确认防火墙放行 8082

# 前端机器（不需要数据库）
./deploy/split.sh frontend --backend-url http://<后端IP>:8082
```

### 2.3 其它命令

```bash
./deploy/split.sh logs      # 跟踪日志
./deploy/split.sh down      # 停止全部
```

### 文件说明

| 文件 | 用途 |
|---|---|
| `docker-compose.split.yaml` | 同机分离编排（两个服务独立，可单独重启） |
| `docker-compose.backend.yaml` | 仅后端，用于跨机时部署在后端机器 |
| `docker-compose.frontend.yaml` | 仅前端，用于跨机时部署在前端机器 |
| `frontend/Dockerfile.split` | 前端镜像，支持运行时注入后端地址 |
| `frontend/nginx.split.conf.template` | nginx 配置模板，`${BACKEND_UPSTREAM}` 启动时渲染 |

> `Dockerfile.split` 的构建上下文是**仓库根目录**（需同时读 `frontend/` 与 `deploy/frontend/`），
> 直接用 compose 即可，不要单独 `docker build ./frontend`。

## 两种方式的区别

| | 一体 | 分开 |
|---|---|---|
| 浏览器访问 | 一个地址 | 一个地址（前端 nginx 反代） |
| 后端是否对外 | 否（仅容器内网） | 是（前端需要能连） |
| 前后端可否跨机 | 否 | 是 |
| 单独升级某一侧 | 需整体重建 | 可单独 `docker compose build backend\|frontend` |
| CORS | 不用配 | 不用配（仍经 nginx 同源反代） |

## 常见问题

**部署后页面打不开 / API 报错**
```bash
docker compose logs --tail=100 <backend|frontend>
```

**登录提示“用户名或密码错误”**
本版本已支持 new-api v1.0.0-rc.34+ 的 Argon2id 密码格式与历史 bcrypt 格式。
若仍失败，确认用的是最新代码，并检查 `users.password` 前缀。

**跨机时前端报 502/504**
说明 nginx 连不上后端。先在前端机器执行：
```bash
curl http://<后端IP>:8082/new-api-stat-api/actuator/health
```
能通再检查 `BACKEND_UPSTREAM` 是否写错（必须带 `http://` 和端口）。

**HTTPS 部署**
在反向代理层终止 TLS，并给后端设置 `SESSION_COOKIE_SECURE=true`。

**数据库时区**
MySQL 用默认 `SET time_zone = '+08:00'`；PostgreSQL 需覆盖：
```bash
DB_CONNECTION_INIT_SQL="SET TIME ZONE 'Asia/Shanghai'"
```
