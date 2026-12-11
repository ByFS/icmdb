# CMDB v2

CMDB(CMDB v2)-- 采集推送, 字段级 diff 冲突裁决, 存储与展示

链路: 采集(iagent,同仓库 `src/iagent/` 子目录)→ JSON → CMDB API → CMDB 存储 → UI 展示服务端只管存储和查询, 采集代码在 `src/iagent/` 子目录, 与后端同仓库一起开发

## 设计决策

已逐项确认的核心取舍:

- **设备标识**:hostname(唯一匹配键;主机改名 = 新设备 + 旧设备残留, 需手工删旧)
- **推送格式**:`agent` / `os` / `mgmt` / `hardware` 四段结构(v2.2);对齐 iagent 采集器实采语义(v2.3):身份字段可空, 身份为 null 的条目自动丢弃,`mgmt` / `hardware` / `ips` 可为 null;仅含顶层 hostname 的旧格式自动归一化兼容
- **nics 语义**:推送体显式标记全量(`agent.full_sync=true`,库中多出的进 diff 候删)/ 增量(只存推送的)
- **冲突裁决**:字段级 diff;同设备已有 pending 时以最新一次推送重算 diff 整体替换(不累计);裁决生效后写 change_history
- **硬件扩展**:网卡(`name` 为身份),内存/CPU(`slot` 为身份),硬盘/电源(`serial_number` 为身份),GPU(`uuid` 为身份);OS 含虚拟化类型 `os.virt`;字段可选, 不推不更新对应类别
- **疑似下线**:查询时动态计算, 默认 1 天(24 小时)阈值, 系统设置页可在线修改(`CMDB_OFFLINE_THRESHOLD_DAYS` 仅作初始默认值),数据不自动删
- **写入权限**:推送 API 为唯一数据写入入口;UI 支持裁决, 删除, 标签,CSV 导入等管理操作
- **设备元数据**:用途(purpose)为 CMDB 元数据(详情页内联编辑,CSV 导入导出, 推送不改);位置/负责人/标签已从界面与 CSV 移除
- **操作审计**:删除/裁决/标签/元数据/用户管理/系统设置等管理操作自动记录审计日志,UI 仅 admin 可查
- **用户与角色**:admin(可操作)/ viewer(只可查看)两级角色,admin 可管理用户, 重置密码;所有用户可改自己密码;推送默认要求登录会话或有效 API 密钥,匿名推送仅在显式设置 `CMDB_ALLOW_ANONYMOUS_PUSH=true` 时允许
- **API 密钥**:命名密钥(`cmdb_` 前缀, 可随时查看/复制/吊销),admin 管理;系统设置开启后生效,采集器配置 `token`(请求头 `X-API-Key`)即可推送;密钥 = 推送 + 只读, 堵住伪造推送
- **删除语义**:DELETE 硬删设备与网卡, 内存,CPU,硬盘, 电源,GPU 数据,change_history 保留(追溯价值)

## 技术栈

- 后端:Python FastAPI + SQLite(SQLModel ORM)
- 前端:Vue 3 + TS + Element Plus(构建产物由 FastAPI 托管, 单服务单端口)
- 采集客户端:Go(单文件 one-shot),位于 `src/iagent/` 子目录

## 快速开始

```bash
# 后端(首次先 uv sync 装依赖)
uv sync
uv run uvicorn cmdb.main:app --port 8080

# 前端 dev(另开终端,/api 代理到 8080)
cd src/web && npm install && npm run dev

# 采集客户端(iagent,Go,同仓库 src/iagent/ 目录)
cd src/iagent && CGO_ENABLED=0 go build -ldflags "-X main.version=0.1.0" -o dist/iagent-0.1.0 ./cmd/iagent
```

生产部署: 前端 `npm run build` 后产物输出到 `src/cmdb/static`,由 FastAPI 托管,
只需启动后端一个服务

数据库备份:`src/scripts/backup_db.py` 用 `VACUUM INTO` 生成一致性快照到仓库根 `backups/`,
保留最近 14 份, 可挂 cron 每日执行:

```cron
40 2 * * * mkdir -p /data/icmdb/backups && /usr/bin/python3 /data/icmdb/src/scripts/backup_db.py >> /data/icmdb/backups/backup.log 2>&1
```


## Docker 部署

镜像已发布到 GHCR, 双架构(linux/amd64 + linux/arm64), 由 GitHub Actions 在 push `main` 与打 `v*` tag 时自动构建:

```bash
docker pull ghcr.io/byfs/icmdb:latest

# SQLite 数据与会话密钥都写进 /data 卷, 升级容器不丢
docker run -d --name cmdb -p 8080:8080 -v cmdb-data:/data ghcr.io/byfs/icmdb:latest

# 首次启动 admin 密码自动生成, 写入 /data/admin_password.txt (0600), 日志只打印路径
docker exec cmdb cat /data/admin_password.txt
# 读取后建议删除: docker exec cmdb rm /data/admin_password.txt

# 也可指定密码
docker run -d -p 8080:8080 -v cmdb-data:/data -e CMDB_ADMIN_PASSWORD=PASSWORD ghcr.io/byfs/icmdb:latest
```

所有环境变量([配置项](#配置项环境变量))都可用 `-e` 传入, 但 `CMDB_DB_PATH` / `CMDB_STATIC_DIR`
镜像内已固定为 `/data/cmdb.db` 与容器内静态目录, 无需覆盖

本地构建镜像(可加 `--platform linux/arm64` 构建另一架构):

```bash
docker build -t icmdb:local .
```


## 测试

```bash
uv run pytest tests/ -v
```

## 配置项(环境变量)

| 环境变量 | 默认 | 说明 |
|---|---|---|
| `CMDB_DB_PATH` | `cmdb.db` | SQLite 数据库文件路径 |
| `CMDB_OFFLINE_THRESHOLD_DAYS` | `1` | 疑似下线阈值(天),仅作系统设置的初始默认值 |
| `CMDB_STATIC_DIR` | `src/cmdb/static` | 前端构建产物目录 |
| `CMDB_ADMIN_USER` | `admin` | 登录用户名 |
| `CMDB_ADMIN_PASSWORD` | 无(自动生成) | 登录密码, 未设置时首次启动生成并写入数据库同目录 `admin_password.txt` (0600) |
| `CMDB_SECRET_KEY` | 无(自动生成) | 会话 cookie 签名密钥, 未设置时随机生成并持久化到 secret.key |
| `CMDB_SESSION_EXPIRE_DAYS` | `7` | 会话有效期(天) |
| `CMDB_ALLOW_ANONYMOUS_PUSH` | `false` | 显式设为 `true` 才允许无会话/无密钥的匿名推送;默认关闭 |

## 文档

- English documentation: [README.en.md](README.en.md) / [docs/en/](docs/en/)
- 全景文档(数据库/接口/推送 JSON 详解与设计评审):[docs/OVERVIEW.md](docs/OVERVIEW.md)
- API 使用文档:[docs/API.md](docs/API.md)
- 示例数据文档:[docs/EXAMPLE.md](docs/EXAMPLE.md)
- 更新日志:[CHANGELOG.md](CHANGELOG.md)
