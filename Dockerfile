# syntax=docker/dockerfile:1

# 多阶段构建: 前端(构建静态产物)→ 后端(uv 装依赖)→ 运行时(单服务单端口)
# 产物: 前端由 FastAPI 托管, SQLite 数据落在 /data 卷, 升级容器不丢数据

# ---- 阶段 1: 前端构建 ----
# build 产物输出到 ../cmdb/static(vite.config.ts),整体拷到运行阶段
FROM node:22-alpine AS web-builder

WORKDIR /app/src/web
COPY src/web/package.json src/web/package-lock.json ./
RUN npm ci

COPY src/web/ ./
RUN npm run build


# ---- 阶段 2: 后端依赖(uv,带锁文件与构建缓存)----
FROM ghcr.io/astral-sh/uv:python3.12-bookworm-slim AS backend-deps

WORKDIR /app
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy

# 只先拷依赖清单, 代码变更不击穿依赖层缓存
COPY pyproject.toml uv.lock ./
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-install-project --no-dev

# 再拷业务代码并安装项目本身(生成 src/cmdb 的包元数据)
COPY pyproject.toml uv.lock ./
COPY src/cmdb/ src/cmdb/
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --frozen --no-dev


# ---- 阶段 3: 运行时 ----
FROM python:3.12-slim-bookworm

LABEL org.opencontainers.image.title="icmdb" \
      org.opencontainers.image.description="CMDB v2 - collector push, field-level diff conflict resolution, storage and display" \
      org.opencontainers.image.source="https://github.com/ByFS/icmdb" \
      org.opencontainers.image.licenses="MIT"

# 非 root 运行; 先建用户, COPY 的 --chown 才能解析到; 数据目录给宿主机挂载卷
RUN groupadd --system appuser \
    && useradd --system --gid appuser --create-home appuser \
    && mkdir -p /data \
    && chown appuser:appuser /data

# uv sync 建的是 .venv(不可移动), 从 deps 阶段整体拷贝
COPY --from=backend-deps --chown=appuser:appuser /app /app
COPY --from=web-builder --chown=appuser:appuser /app/src/cmdb/static /app/src/cmdb/static

USER appuser

# 代码在 /app/src(src-layout), 运行时需要 PYTHONPATH
WORKDIR /app
ENV PYTHONPATH=/app/src \
    PATH="/app/.venv/bin:$PATH" \
    # 数据库与会话密钥都写进 /data 卷, 容器升级不丢
    CMDB_DB_PATH=/data/cmdb.db \
    CMDB_STATIC_DIR=/app/src/cmdb/static

VOLUME ["/data"]
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/', timeout=3)"]

CMD ["python", "-m", "uvicorn", "cmdb.main:app", "--host", "0.0.0.0", "--port", "8080"]
