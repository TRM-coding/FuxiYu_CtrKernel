# FuxiYu Ctrl 服务镜像。
#
# 运行契约：
#   - 入口固定为 `python run.py`；run.py 自己拉起并看护 Node 链路子进程。
#   - 单副本，230 使用 Linux host network，监听 5000。
#   - 配置/证书/pin/日志都在运行时挂载，镜像内不得出现 .env、*.db、证书或私钥。
#   - 包目录必须是 /app/FuxiYu_CtrKernel，WORKDIR 同目录；run.py 依赖该目录名做包导入。
#
# 基础镜像可用 --build-arg PYTHON_IMAGE=... 指向目标机可用的镜像仓库；
# 不写默认凭据、不执行 apt 升级，避免构建结果随外网漂移。

ARG PYTHON_IMAGE=python:3.10-slim-bookworm
FROM ${PYTHON_IMAGE}

# CTRL_INTERNAL_TOKEN_FILE 用绝对路径，保证 API 主进程与 WSS 子进程使用同一 token 文件。
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    CTRL_INTERNAL_TOKEN_FILE=/app/FuxiYu_CtrKernel/certs/internal_token

WORKDIR /app/FuxiYu_CtrKernel

# 先装依赖，利用层缓存；requirements.txt 是唯一依赖清单。
# PIP_INDEX_URL 可选，供目标机使用内网/镜像源；不写入默认值，避免构建依赖外网漂移。
ARG PIP_INDEX_URL=
COPY requirements.txt ./
RUN if [ -n "$PIP_INDEX_URL" ]; then \
        python -m pip install --no-cache-dir --index-url "$PIP_INDEX_URL" -r requirements.txt; \
    else \
        python -m pip install --no-cache-dir -r requirements.txt; \
    fi

# 源码由 .dockerignore 严格裁剪；秘密材料不会进入构建上下文。
COPY . .

# 保留空目录占位；运行时以宿主机现有 certs/pinned_certs/logs 覆盖挂载。
RUN mkdir -p certs pinned_certs logs \
    && touch certs/.gitkeep pinned_certs/.gitkeep logs/.gitkeep

EXPOSE 5000

# 应用在 create_app 完成建表/种子后才监听，因此 TCP 探测即可。
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=6 \
    CMD python -c "import socket; socket.create_connection(('127.0.0.1', 5000), 3).close()"

CMD ["python", "run.py"]
