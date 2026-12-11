#!/usr/bin/env bash
# FuxiYu next 环境完整部署脚本（在 230 上以 wyw 身份执行）。
#
# 覆盖能力：
#   1. 预检：源码、现有身份材料、MySQL 3307、Docker、端口与旧服务识别
#   2. 生成/校验受限运行 env（600，秘密只在目标机文件内，不输出）
#   3. 在本机构建 Ctrl/Web 镜像（revision label = 两个源码 SHA）
#   4. 只停 next Ctrl systemd 与 next Web PM2，保留 Node/3306/其他环境
#   5. 以 host network 启动 Ctrl/Web 容器（127.0.0.1:5000 / 5173）
#   6. 真实 HTTP、静态资源、DB、Node 链路、镜像 label 验证
#   7. 失败时恢复旧容器/旧 systemd/旧 PM2，并以非 0 退出（不伪造成功）
#
# 约定：
#   - 不构建/迁移数据库；fuxi-next-mysql 与 127.0.0.1:3307 必须由 Phase A 先完成。
#   - Ctrl 的 .env 从 $FUXI_CTRL_HOME/.env 复制为 600 的 ctrl.env；Docker 只读挂载，
#     不写入镜像，也不把任何秘密值输出到日志。
#   - Web 的 certs/web.pem、web-key.pem 只读挂载；Ctrl 的 certs/pinned_certs/logs
#     直接挂载现有路径，保留 CA、pin 与 internal_token 身份。
#
# 必填环境变量：
#   FUXI_RELEASE_TAG  本次发布标签（同时用于两个镜像 tag）
#   FUXI_CTRL_SHA     Ctrl 源码 commit SHA
#   FUXI_WEB_SHA      Web 源码 commit SHA
#   FUXI_WEB_SRC      Web 源码目录（含 Dockerfile）
# 可选环境变量见下方默认值；不要为秘密设置命令行参数。

set -Eeuo pipefail
umask 022

log() { printf '[deploy-next] %s\n' "$*"; }
die() { printf '[deploy-next] ERROR: %s\n' "$*" >&2; exit 1; }

FUXI_RELEASE_TAG=${FUXI_RELEASE_TAG:-}
FUXI_CTRL_SHA=${FUXI_CTRL_SHA:-}
FUXI_WEB_SHA=${FUXI_WEB_SHA:-}
FUXI_WEB_SRC=${FUXI_WEB_SRC:-}

[ -n "$FUXI_RELEASE_TAG" ] || die "FUXI_RELEASE_TAG 未设置"
[ -n "$FUXI_CTRL_SHA" ] || die "FUXI_CTRL_SHA 未设置"
[ -n "$FUXI_WEB_SHA" ] || die "FUXI_WEB_SHA 未设置"
[ -n "$FUXI_WEB_SRC" ] || die "FUXI_WEB_SRC 未设置"

[[ "$FUXI_RELEASE_TAG" =~ ^[A-Za-z0-9._-]+$ ]] || die "FUXI_RELEASE_TAG 含非法字符"
[[ "$FUXI_CTRL_SHA" =~ ^[0-9a-fA-F]{40}$ ]] || die "FUXI_CTRL_SHA 必须是 40 位 commit SHA"
[[ "$FUXI_WEB_SHA" =~ ^[0-9a-fA-F]{40}$ ]] || die "FUXI_WEB_SHA 必须是 40 位 commit SHA"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
FUXI_CTRL_SRC=${FUXI_CTRL_SRC:-$(cd -- "$SCRIPT_DIR/.." && pwd)}

FUXI_NEXT_ROOT=${FUXI_NEXT_ROOT:-/home/wyw/FuxiYu_Next}
FUXI_CTRL_HOME=${FUXI_CTRL_HOME:-$FUXI_NEXT_ROOT/FuxiYu_CtrKernel}
FUXI_WEB_HOME=${FUXI_WEB_HOME:-$FUXI_NEXT_ROOT/FuxiYu_Web}
FUXI_DEPLOY_ROOT=${FUXI_DEPLOY_ROOT:-$FUXI_NEXT_ROOT/cicd}
FUXI_ENV_DIR=${FUXI_ENV_DIR:-$FUXI_DEPLOY_ROOT/env}
FUXI_CTRL_ENV=${FUXI_CTRL_ENV:-$FUXI_ENV_DIR/ctrl.env}
FUXI_WEB_ENV=${FUXI_WEB_ENV:-$FUXI_ENV_DIR/web.env}

FUXI_CTRL_CONTAINER=${FUXI_CTRL_CONTAINER:-fuxi-next-ctrl}
FUXI_WEB_CONTAINER=${FUXI_WEB_CONTAINER:-fuxi-next-web}
FUXI_CTRL_IMAGE=${FUXI_CTRL_IMAGE:-fuxi-ctrl}
FUXI_WEB_IMAGE=${FUXI_WEB_IMAGE:-fuxi-web}

FUXI_CTRL_UNIT=${FUXI_CTRL_UNIT:-}
FUXI_WEB_PM2_NAME=${FUXI_WEB_PM2_NAME:-FuxiYu}
FUXI_WEB_PM2_CWD=${FUXI_WEB_PM2_CWD:-$FUXI_WEB_HOME}
FUXI_DB_CONTAINER=${FUXI_DB_CONTAINER:-fuxi-next-mysql}

FUXI_WEB_IP=${FUXI_WEB_IP:-192.168.5.230}
FUXI_CTRL_PORT=${FUXI_CTRL_PORT:-5000}
FUXI_WEB_PORT=${FUXI_WEB_PORT:-5173}
# 仅用于验证“其他 Node 的 last_seen 推进”，排除 230 本机 Node 地址。
FUXI_LOCAL_NODE_IPS=${FUXI_LOCAL_NODE_IPS:-127.0.0.1,::1,localhost,192.168.5.230}

FUXI_RUNTIME_DIR=${FUXI_RUNTIME_DIR:-$FUXI_DEPLOY_ROOT/runtime}
FUXI_CTRL_RUNTIME=${FUXI_CTRL_RUNTIME:-$FUXI_RUNTIME_DIR/ctrl}
FUXI_WEB_RUNTIME=${FUXI_WEB_RUNTIME:-$FUXI_RUNTIME_DIR/web}

# 230 已从现有 SWR 镜像源拉取并 tag 下列基础镜像；默认直接用本地 tag。
# 目标机若有其他可用仓库，可用 FUXI_PYTHON_IMAGE/FUXI_NODE_IMAGE 覆盖。
FUXI_PYTHON_IMAGE=${FUXI_PYTHON_IMAGE:-python:3.10-slim-bookworm}
FUXI_NODE_IMAGE=${FUXI_NODE_IMAGE:-node:22-bookworm-slim}
# 目标机访问 PyPI 的镜像源；默认使用已验证快源，可用环境变量覆盖。
FUXI_PIP_INDEX_URL=${FUXI_PIP_INDEX_URL:-https://pypi.tuna.tsinghua.edu.cn/simple}
FUXI_NPM_REGISTRY=${FUXI_NPM_REGISTRY:-}

DEPLOY_OK=0
DEPLOY_STARTED=0
CTRL_NEW_STARTED=0
WEB_NEW_STARTED=0
CTRL_UNIT=""
WEB_PM2_WAS_ONLINE=0
WEB_PM2_ID=""
WEB_PM2_SOURCE=""
CTRL_PREV=""
WEB_PREV=""
PM2_BIN=""

on_exit() {
    local rc=$?
    trap - EXIT
    set +e
    if [ "$DEPLOY_OK" = 1 ] || [ "$DEPLOY_STARTED" != 1 ]; then
        exit "$rc"
    fi

    log "部署失败（exit $rc），恢复旧运行态；完整容器日志保留在目标机，未输出到构建日志"

    if [ "$CTRL_NEW_STARTED" = 1 ]; then
        docker rm -f "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1 || true
    fi
    if [ -n "$CTRL_PREV" ] && docker inspect "$CTRL_PREV" >/dev/null 2>&1; then
        docker rename "$CTRL_PREV" "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1 || true
        docker start "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1 || true
    elif [ "$CTRL_NEW_STARTED" = 0 ] && docker inspect "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1; then
        # 旧容器已停但还没改名/替换：直接拉起来。
        docker start "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1 || true
    else
        # 首次从 systemd 切容器时，旧单元已由父代理一次性 stop+disable；
        # 本脚本没有 sudo，不能也不应在这里重启 systemd。
        log "旧 Ctrl systemd 不由本脚本重启（无 sudo；旧单元已被父代理停用）"
    fi

    if [ "$WEB_NEW_STARTED" = 1 ]; then
        docker rm -f "$FUXI_WEB_CONTAINER" >/dev/null 2>&1 || true
    fi
    if [ -n "$WEB_PREV" ] && docker inspect "$WEB_PREV" >/dev/null 2>&1; then
        docker rename "$WEB_PREV" "$FUXI_WEB_CONTAINER" >/dev/null 2>&1 || true
        docker start "$FUXI_WEB_CONTAINER" >/dev/null 2>&1 || true
    elif [ "$WEB_NEW_STARTED" = 0 ] && docker inspect "$FUXI_WEB_CONTAINER" >/dev/null 2>&1; then
        docker start "$FUXI_WEB_CONTAINER" >/dev/null 2>&1 || true
    elif [ "$WEB_PM2_WAS_ONLINE" = 1 ]; then
        if [ -n "$PM2_BIN" ] && [ -n "$WEB_PM2_ID" ]; then
            timeout 30s "$PM2_BIN" start "$WEB_PM2_ID" >/dev/null 2>&1 || true
            timeout 30s "$PM2_BIN" save >/dev/null 2>&1 || true
        fi
    fi

    exit "$rc"
}
trap on_exit EXIT

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"
}

for cmd in docker systemctl curl ssh tar awk sed grep install stat python3 timeout; do
    need_cmd "$cmd"
done
command -v ss >/dev/null 2>&1 || die "缺少命令：ss（iproute2）"

RUN_UID=$(id -u)
RUN_GID=$(id -g)

[ -d "$FUXI_CTRL_SRC" ] || die "Ctrl 源码目录不存在：$FUXI_CTRL_SRC"
[ -s "$FUXI_CTRL_SRC/Dockerfile" ] || die "缺少 Ctrl Dockerfile：$FUXI_CTRL_SRC/Dockerfile"
[ -d "$FUXI_WEB_SRC" ] || die "Web 源码目录不存在：$FUXI_WEB_SRC"
[ -s "$FUXI_WEB_SRC/Dockerfile" ] || die "缺少 Web Dockerfile：$FUXI_WEB_SRC/Dockerfile"

# ── 1. 预检 ────────────────────────────────────────────────────────────────

# 身份材料与 env 的权威副本在 cicd/runtime 与 cicd/env；旧源码仓库只在
# 首次缺失时作为 seed，之后允许被清理，不再参与每次发布。

docker inspect -f '{{.State.Running}}' "$FUXI_DB_CONTAINER" 2>/dev/null | grep -qx true \
    || die "MySQL 容器未运行：$FUXI_DB_CONTAINER（Phase A 未完成）"
ss -H -ltn 'sport = :3307' 2>/dev/null | grep -q . \
    || die "127.0.0.1:3307 未监听（Phase A 未完成）"

mkdir -p "$FUXI_ENV_DIR" "$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG"

# ── 2. env 文件（秘密只落目标机 600 文件，不输出）───────────────────────────

read_env() {
    local key=$1 file=$2 line
    line=$(grep -m1 -E "^[[:space:]]*${key}=" "$file" 2>/dev/null || true)
    [ -n "$line" ] || return 1
    printf '%s' "${line#*=}" | tr -d '\r'
}

unquote() {
    local v=$1
    v=${v#\"}; v=${v%\"}
    v=${v#\'}; v=${v%\'}
    printf '%s' "$v"
}

set_env_key() {
    local file=$1 key=$2 value=$3 tmp
    tmp=$(mktemp)
    awk -v k="$key" -v v="$value" '
        BEGIN { done = 0 }
        $0 ~ "^[[:space:]]*" k "=" { print k "=" v; done = 1; next }
        { print }
        END { if (!done) print k "=" v }
    ' "$file" > "$tmp"
    install -m 600 "$tmp" "$file"
    rm -f "$tmp"
}

# 解析 DATABASE_URL；只输出失败类别，绝不回显含密码的 URL。
DB_URL_PARSE_PY='import sys
from urllib.parse import urlsplit
raw = sys.stdin.read().strip()
try:
    parsed = urlsplit(raw)
except Exception:
    print("invalid", file=sys.stderr)
    sys.exit(2)
scheme = parsed.scheme.lower()
if not (scheme == "mysql" or scheme.startswith("mysql+")):
    print("scheme", file=sys.stderr)
    sys.exit(3)
if parsed.hostname != "127.0.0.1":
    print("host", file=sys.stderr)
    sys.exit(4)
try:
    port = parsed.port
except ValueError:
    port = None
if port != 3307:
    print("port", file=sys.stderr)
    sys.exit(5)
if parsed.path.strip("/") != "fuxi_next":
    print("database", file=sys.stderr)
    sys.exit(6)
if not parsed.username:
    print("user", file=sys.stderr)
    sys.exit(7)
# 既有账号允许空口令；DATABASE_URL 不强制 password 非空。
sys.exit(0)'

prepare_ctrl_env() {
    local source="$FUXI_CTRL_HOME/.env" tmp

    # 已有 cicd/env/ctrl.env 是权威；旧源码 .env 只在首次 seed 时读取。
    if [ -s "$FUXI_CTRL_ENV" ]; then
        chmod 600 "$FUXI_CTRL_ENV"
    elif [ -s "$source" ]; then
        tmp=$(mktemp)
        sed -e 's/\r$//' -e 's/^[[:space:]]*export[[:space:]]\{1,\}//' "$source" > "$tmp"
        install -m 600 "$tmp" "$FUXI_CTRL_ENV"
        rm -f "$tmp"

        # 首次 seed 才规范容器内路径；后续运行 env 已持久化，不再改写。
        set_env_key "$FUXI_CTRL_ENV" CTRL_IP 127.0.0.1
        set_env_key "$FUXI_CTRL_ENV" CTRL_PORT "$FUXI_CTRL_PORT"
        set_env_key "$FUXI_CTRL_ENV" WEB_IP "$FUXI_WEB_IP"
        set_env_key "$FUXI_CTRL_ENV" WEB_PORT "$FUXI_WEB_PORT"
        set_env_key "$FUXI_CTRL_ENV" ENABLE_SSL true
        set_env_key "$FUXI_CTRL_ENV" CTRL_CERTS_DIR /app/FuxiYu_CtrKernel/certs
        set_env_key "$FUXI_CTRL_ENV" SSL_CERT_PATH certs/ctrl.pem
        set_env_key "$FUXI_CTRL_ENV" SSL_KEY_PATH certs/ctrl-key.pem
        set_env_key "$FUXI_CTRL_ENV" CTRL_CA_CERT_FILE certs/ctrl_ca.pem
        set_env_key "$FUXI_CTRL_ENV" CTRL_CA_KEY_FILE certs/ctrl_ca-key.pem
        set_env_key "$FUXI_CTRL_ENV" CTRL_INTERNAL_TOKEN_FILE /app/FuxiYu_CtrKernel/certs/internal_token
        set_env_key "$FUXI_CTRL_ENV" CTRL_LOG_DIR /app/FuxiYu_CtrKernel/logs
    else
        die "缺少首次 seed 来源：$source，且 $FUXI_CTRL_ENV 不存在"
    fi

    chmod 600 "$FUXI_CTRL_ENV"
    local mode
    mode=$(stat -c '%a' "$FUXI_CTRL_ENV")
    [ "$mode" = 600 ] || die "Ctrl env 权限必须是 600，实际 $mode"

    local db_url db_error sqlurl sqlport sqlname
    if db_url=$(read_env DATABASE_URL "$FUXI_CTRL_ENV") && [ -n "$(unquote "$db_url")" ]; then
        db_url=$(unquote "$db_url")
        if ! db_error=$(printf '%s' "$db_url" | python3 -c "$DB_URL_PARSE_PY" 2>&1); then
            die "DATABASE_URL 目标校验失败（${db_error:-parse}）；要求 MySQL 127.0.0.1:3307/fuxi_next"
        fi
    else
        # 无 DATABASE_URL 时按项目 config 的实际字段校验，不使用默认值掩盖错配。
        sqlurl=$(unquote "$(read_env SQLURL "$FUXI_CTRL_ENV" || true)")
        sqlport=$(unquote "$(read_env SQLPORT "$FUXI_CTRL_ENV" || true)")
        sqlname=$(unquote "$(read_env SQLNAME "$FUXI_CTRL_ENV" || true)")
        [ "$sqlurl" = "127.0.0.1" ] || die "SQLURL 必须是 127.0.0.1（实际配置不匹配）"
        [ "$sqlport" = "3307" ] || die "SQLPORT 必须是 3307（实际配置不匹配）"
        [ "$sqlname" = "fuxi_next" ] || die "SQLNAME 必须是 fuxi_next（实际配置不匹配）"
        [ -n "$(read_env SQLUSER "$FUXI_CTRL_ENV" || true)" ] || die "Ctrl env 缺少 SQLUSER"
        # SQLPASSWORD 字段必须存在，但既有账号允许空口令；空值不视为缺字段。
        if ! read_env SQLPASSWORD "$FUXI_CTRL_ENV" >/dev/null; then
            die "Ctrl env 缺少 SQLPASSWORD 字段（空值合法）"
        fi
    fi
}

prepare_web_env() {
    local tmp
    if [ -s "$FUXI_WEB_ENV" ]; then
        chmod 600 "$FUXI_WEB_ENV"
        [ "$(stat -c '%a' "$FUXI_WEB_ENV")" = 600 ] || die "Web env 权限必须是 600"
        return 0
    fi
    tmp=$(mktemp)
    cat > "$tmp" <<EOF
# 由 deploy-next.sh 生成；只含 Web 运行配置，不含秘密。
CTRL_IP=127.0.0.1
CTRL_PORT=$FUXI_CTRL_PORT
CTRL_SCHEME=https
CTRL_TLS_VERIFY=false
WEB_IP=$FUXI_WEB_IP
WEB_HOST=0.0.0.0
WEB_PORT=$FUXI_WEB_PORT
ENABLE_SSL=true
PROXY_TIMEOUT_MS=120000
EOF
    install -m 600 "$tmp" "$FUXI_WEB_ENV"
    rm -f "$tmp"
    [ "$(stat -c '%a' "$FUXI_WEB_ENV")" = 600 ] || die "Web env 权限必须是 600"
}

prepare_ctrl_env
prepare_web_env
log "运行 env 已就绪（600，内容不输出）"

# ── 2b. 身份材料复制到运行时目录（0600），不直接绑定/修改原 664 材料 ─────────

prepare_runtime_material() {
    local f name token_tmp
    install -d -m 700 "$FUXI_CTRL_RUNTIME/certs" "$FUXI_CTRL_RUNTIME/pinned_certs" \
        "$FUXI_CTRL_RUNTIME/logs" "$FUXI_WEB_RUNTIME/certs"

    # 运行时副本一旦存在即为权威；旧仓库只在首次缺失时 seed，之后可被清理。
    for f in ctrl.pem ctrl-key.pem ctrl_ca.pem ctrl_ca-key.pem; do
        if [ -s "$FUXI_CTRL_RUNTIME/certs/$f" ]; then
            chmod 600 "$FUXI_CTRL_RUNTIME/certs/$f"
            continue
        fi
        [ -s "$FUXI_CTRL_HOME/certs/$f" ] \
            || die "首次 seed 缺少 Ctrl 身份材料：$FUXI_CTRL_HOME/certs/$f"
        install -m 600 "$FUXI_CTRL_HOME/certs/$f" "$FUXI_CTRL_RUNTIME/certs/$f"
        cmp -s "$FUXI_CTRL_HOME/certs/$f" "$FUXI_CTRL_RUNTIME/certs/$f" \
            || die "Ctrl 证书首次 seed 后不一致：$f"
    done

    if [ -s "$FUXI_CTRL_RUNTIME/certs/internal_token" ]; then
        chmod 600 "$FUXI_CTRL_RUNTIME/certs/internal_token"
    elif [ -s "$FUXI_CTRL_HOME/certs/internal_token" ]; then
        install -m 600 "$FUXI_CTRL_HOME/certs/internal_token" "$FUXI_CTRL_RUNTIME/certs/internal_token"
        cmp -s "$FUXI_CTRL_HOME/certs/internal_token" "$FUXI_CTRL_RUNTIME/certs/internal_token" \
            || die "internal_token 首次 seed 后不一致"
    else
        token_tmp=$(mktemp)
        python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > "$token_tmp"
        install -m 600 "$token_tmp" "$FUXI_CTRL_RUNTIME/certs/internal_token"
        rm -f "$token_tmp"
        log "首次部署生成 internal_token（0600，后续复用）"
    fi

    # pin 只补缺失项，绝不覆盖运行时已有/后续新生成的 pin。
    for f in "$FUXI_CTRL_HOME"/pinned_certs/*; do
        [ -f "$f" ] || continue
        name=$(basename "$f")
        [ "$name" = .gitkeep ] && continue
        if [ -s "$FUXI_CTRL_RUNTIME/pinned_certs/$name" ]; then
            chmod 600 "$FUXI_CTRL_RUNTIME/pinned_certs/$name"
            continue
        fi
        install -m 600 "$f" "$FUXI_CTRL_RUNTIME/pinned_certs/$name"
        cmp -s "$f" "$FUXI_CTRL_RUNTIME/pinned_certs/$name" \
            || die "pinned_certs 首次 seed 后不一致：$name"
    done

    for f in web.pem web-key.pem; do
        if [ -s "$FUXI_WEB_RUNTIME/certs/$f" ]; then
            chmod 600 "$FUXI_WEB_RUNTIME/certs/$f"
            continue
        fi
        [ -s "$FUXI_WEB_HOME/certs/$f" ] \
            || die "首次 seed 缺少 Web 证书：$FUXI_WEB_HOME/certs/$f"
        install -m 600 "$FUXI_WEB_HOME/certs/$f" "$FUXI_WEB_RUNTIME/certs/$f"
        cmp -s "$FUXI_WEB_HOME/certs/$f" "$FUXI_WEB_RUNTIME/certs/$f" \
            || die "Web 证书首次 seed 后不一致：$f"
    done
}

prepare_runtime_material
log "运行时身份已就绪（首次 seed 0600，后续复用；原文件未改）"

# ── 3. 镜像构建与镜像内秘密检查 ─────────────────────────────────────────────

build_image() {
    local dockerfile_dir=$1 image=$2 sha=$3 title=$4
    local -a args=(
        --label "org.opencontainers.image.title=$title"
        --label "org.opencontainers.image.revision=$sha"
        --label "org.opencontainers.image.version=$FUXI_RELEASE_TAG"
    )
    if [ "$title" = fuxi-ctrl ] && [ -n "$FUXI_PYTHON_IMAGE" ]; then
        args+=(--build-arg "PYTHON_IMAGE=$FUXI_PYTHON_IMAGE")
    fi
    if [ "$title" = fuxi-ctrl ] && [ -n "$FUXI_PIP_INDEX_URL" ]; then
        args+=(--build-arg "PIP_INDEX_URL=$FUXI_PIP_INDEX_URL")
    fi
    if [ "$title" = fuxi-web ] && [ -n "$FUXI_NODE_IMAGE" ]; then
        args+=(--build-arg "NODE_IMAGE=$FUXI_NODE_IMAGE")
    fi
    if [ "$title" = fuxi-web ] && [ -n "$FUXI_NPM_REGISTRY" ]; then
        args+=(--build-arg "NPM_REGISTRY=$FUXI_NPM_REGISTRY")
    fi
    docker build "${args[@]}" -t "$image:$FUXI_RELEASE_TAG" "$dockerfile_dir"
}

assert_image_env_clean() {
    local image=$1 dump
    dump=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$image")
    if printf '%s\n' "$dump" | grep -Eq '^(MAIL_PASSWORD|SQLPASSWORD|MYSQL_PASSWORD|MYSQL_ROOT_PASSWORD|DATABASE_URL|SECRET_KEY)='; then
        die "镜像 Config.Env 含秘密键：$image"
    fi
}

assert_ctrl_image_files() {
    local image=$1
    docker run --rm --entrypoint sh "$image" -c '
        set -eu
        cd /app/FuxiYu_CtrKernel
        for p in .env .env.local; do
            [ ! -e "$p" ] || { echo "unexpected file in image: $p" >&2; exit 1; }
        done
        if find . -type f \( -name "*.db" -o -name "*.sqlite*" \) -print -quit | grep -q .; then
            echo "database file in image" >&2
            exit 1
        fi
        for p in certs/*.pem certs/*.key certs/internal_token pinned_certs/*.pem logs/*.log; do
            [ ! -e "$p" ] || { echo "secret-like file in image: $p" >&2; exit 1; }
        done
    '
}

assert_web_image_files() {
    local image=$1
    docker run --rm --entrypoint sh "$image" -c '
        set -eu
        cd /app
        for p in .env; do
            [ ! -e "$p" ] || { echo "unexpected file in image: $p" >&2; exit 1; }
        done
        if find . -type f \( -name "*.db" -o -name "*.sqlite*" \) -print -quit | grep -q .; then
            echo "database file in image" >&2
            exit 1
        fi
        for p in certs/*.pem certs/*.key; do
            [ ! -e "$p" ] || { echo "secret-like file in image: $p" >&2; exit 1; }
        done
        test -s dist/index.html
        test -s scripts/start.mjs
        test -s scripts/start-config.mjs
    '
}

log "构建 Ctrl 镜像 $FUXI_CTRL_IMAGE:$FUXI_RELEASE_TAG（revision=$FUXI_CTRL_SHA）"
build_image "$FUXI_CTRL_SRC" "$FUXI_CTRL_IMAGE" "$FUXI_CTRL_SHA" fuxi-ctrl
assert_image_env_clean "$FUXI_CTRL_IMAGE:$FUXI_RELEASE_TAG"
assert_ctrl_image_files "$FUXI_CTRL_IMAGE:$FUXI_RELEASE_TAG"

log "构建 Web 镜像 $FUXI_WEB_IMAGE:$FUXI_RELEASE_TAG（revision=$FUXI_WEB_SHA）"
build_image "$FUXI_WEB_SRC" "$FUXI_WEB_IMAGE" "$FUXI_WEB_SHA" fuxi-web
assert_image_env_clean "$FUXI_WEB_IMAGE:$FUXI_RELEASE_TAG"
assert_web_image_files "$FUXI_WEB_IMAGE:$FUXI_RELEASE_TAG"

# ── 4. 识别旧服务（systemd 由父代理一次性 stop+disable；本脚本只停 PM2）──────

match_ctrl_unit() {
    local unit=$1 wd execstart
    wd=$(systemctl show -p WorkingDirectory --value "$unit" 2>/dev/null || true)
    [ "$wd" = "-" ] && wd=""
    if [ -n "$wd" ] && [ "$wd" = "$FUXI_CTRL_HOME" ]; then
        return 0
    fi
    # ExecStart 可能只是 `python run.py`，因此不能要求它带全路径；WorkingDirectory
    # 已能唯一定位 next 目录，这里只作为旧 unit 的补充匹配。
    execstart=$(systemctl show -p ExecStart --value "$unit" 2>/dev/null || true)
    printf '%s' "$execstart" | grep -Fq "$FUXI_CTRL_HOME" && return 0
    return 1
}

find_ctrl_unit() {
    local units unit
    local -a found=()

    if [ -n "$FUXI_CTRL_UNIT" ]; then
        match_ctrl_unit "$FUXI_CTRL_UNIT" \
            || { printf 'FUXI_CTRL_UNIT 的 WorkingDirectory/ExecStart 不指向 %s\n' "$FUXI_CTRL_HOME" >&2; return 2; }
        printf '%s' "$FUXI_CTRL_UNIT"
        return 0
    fi

    units=$(systemctl list-unit-files --type=service --no-legend 2>/dev/null \
        | awk '{print $1}' | grep -i fuxi || true)
    if [ -z "$units" ]; then
        units=$(systemctl list-unit-files --type=service --no-legend 2>/dev/null | awk '{print $1}')
    fi

    while IFS= read -r unit; do
        [ -n "$unit" ] || continue
        if match_ctrl_unit "$unit"; then
            found+=("$unit")
        fi
    done <<< "$units"

    if [ ${#found[@]} -eq 1 ]; then
        printf '%s' "${found[0]}"
        return 0
    fi
    if [ ${#found[@]} -gt 1 ]; then
        printf '识别到多个 next Ctrl 单元：%s\n' "${found[*]}" >&2
        return 2
    fi
    return 1
}

load_pm2() {
    local candidate
    if [ -n "$PM2_BIN" ]; then
        return 0
    fi
    if command -v pm2 >/dev/null 2>&1; then
        PM2_BIN=$(command -v pm2)
        return 0
    fi

    # 非交互 SSH 的 PATH 通常没有 nvm；加载已有 nvm，不固定 Node 版本。
    if [ -s "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]; then
        # shellcheck disable=SC1090
        . "${NVM_DIR:-$HOME/.nvm}/nvm.sh" >/dev/null 2>&1 || true
        if command -v pm2 >/dev/null 2>&1; then
            PM2_BIN=$(command -v pm2)
            return 0
        fi
    fi

    for candidate in "$HOME"/.nvm/versions/node/*/bin/pm2 \
                     "$HOME"/.npm-global/bin/pm2 \
                     "$HOME"/.local/bin/pm2 \
                     /usr/local/bin/pm2; do
        if [ -x "$candidate" ]; then
            PM2_BIN=$candidate
            PATH="$(dirname "$candidate"):$PATH"
            export PATH
            return 0
        fi
    done
    return 1
}

# 解析 pm2 jlist / ~/.pm2/dump.pm2；按 name + pm_cwd 精确定位 next Web，
# 返回 status|pm_id，不输出 env（可能含秘密）。合法 JSON 但未匹配返回 3，
# 以便调用方区分“PM2 明确没有该应用”与“jlist 不可用，需回退 dump”。
PM2_PARSE_PY='import json, os, sys
name = sys.argv[1]
cwd = os.path.realpath(sys.argv[2])
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if isinstance(data, dict):
    data = data.get("apps") or data.get("processes") or []
for proc in data:
    env = proc.get("pm2_env") or proc
    if (proc.get("name") or env.get("name")) != name:
        continue
    pm_cwd = env.get("pm_cwd") or proc.get("pm_cwd") or ""
    if not pm_cwd or os.path.realpath(pm_cwd) != cwd:
        continue
    status = env.get("status") or proc.get("status") or ""
    pm_id = proc.get("pm_id")
    if pm_id is None:
        pm_id = env.get("pm_id")
    try:
        pm_id = int(pm_id)
    except (TypeError, ValueError):
        continue
    if not status:
        continue
    print("{0}|{1}".format(status, pm_id))
    sys.exit(0)
sys.exit(3)'

pm2_lookup() {
    local json result rc
    [ -n "$PM2_BIN" ] || return 1

    # pm2 jlist 曾出现 15s 超时：统一 timeout 10s；合法结果优先，不再读可能过期的 dump。
    json=$(timeout 10s "$PM2_BIN" jlist 2>/dev/null || true)
    if [ -n "$json" ]; then
        set +e
        result=$(printf '%s' "$json" | python3 -c "$PM2_PARSE_PY" \
            "$FUXI_WEB_PM2_NAME" "$FUXI_WEB_PM2_CWD" 2>/dev/null)
        rc=$?
        set -e
        if [ "$rc" -eq 0 ] && [ -n "$result" ]; then
            printf '%s|jlist' "$result"
            return 0
        fi
        if [ "$rc" -eq 3 ]; then
            # jlist 明确无匹配：不回退 dump（避免按过期 id 操作其他环境）。
            return 1
        fi
    fi
    if [ -s "$HOME/.pm2/dump.pm2" ]; then
        set +e
        result=$(python3 -c "$PM2_PARSE_PY" "$FUXI_WEB_PM2_NAME" "$FUXI_WEB_PM2_CWD" \
            < "$HOME/.pm2/dump.pm2" 2>/dev/null)
        rc=$?
        set -e
        if [ "$rc" -eq 0 ] && [ -n "$result" ]; then
            printf '%s|dump' "$result"
            return 0
        fi
    fi
    return 1
}

set +e
CTRL_UNIT=$(find_ctrl_unit)
unit_rc=$?
set -e
if [ "$unit_rc" -eq 2 ]; then
    die "无法唯一识别 next Ctrl systemd 单元；请显式设置 FUXI_CTRL_UNIT"
fi
if [ "$unit_rc" -ne 0 ] && ! docker inspect "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1; then
    die "未找到 next Ctrl systemd 单元，也没有既有 Ctrl 容器"
fi
if [ -n "$CTRL_UNIT" ]; then
    if systemctl is-active --quiet "$CTRL_UNIT"; then
        die "next Ctrl 单元 $CTRL_UNIT 仍在运行；请父代理先一次性 systemctl stop+disable，本脚本不调用 sudo"
    fi
    if systemctl is-enabled --quiet "$CTRL_UNIT" 2>/dev/null; then
        die "next Ctrl 单元 $CTRL_UNIT 仍 enabled；请父代理先一次性 disable，避免重启后与容器抢 5000"
    fi
fi

if load_pm2; then
    pm2_info=$(pm2_lookup || true)
    if [ -n "$pm2_info" ]; then
        IFS='|' read -r pm2_state WEB_PM2_ID WEB_PM2_SOURCE <<< "$pm2_info"
        case "$WEB_PM2_ID" in
            ''|*[!0-9]*) die "PM2 解析结果缺少有效 pm_id（source=$WEB_PM2_SOURCE）" ;;
        esac
        [ "$pm2_state" = online ] && WEB_PM2_WAS_ONLINE=1
    elif ! docker inspect "$FUXI_WEB_CONTAINER" >/dev/null 2>&1; then
        die "pm2 中未找到 name=$FUXI_WEB_PM2_NAME cwd=$FUXI_WEB_PM2_CWD 的 next Web"
    fi
elif ! docker inspect "$FUXI_WEB_CONTAINER" >/dev/null 2>&1; then
    die "未找到 pm2（含 nvm 路径），且没有既有 Web 容器"
fi

log "旧 next 服务：Ctrl unit=${CTRL_UNIT:-<none>}（已停用），Web PM2=${FUXI_WEB_PM2_NAME} id=${WEB_PM2_ID:-<none>} source=${WEB_PM2_SOURCE:-<none>} cwd=$FUXI_WEB_PM2_CWD（was_online=$WEB_PM2_WAS_ONLINE）"
DEPLOY_STARTED=1
if [ "$WEB_PM2_WAS_ONLINE" = 1 ]; then
    timeout 30s "$PM2_BIN" stop "$WEB_PM2_ID" >/dev/null \
        || die "按 pm_id=$WEB_PM2_ID（source=$WEB_PM2_SOURCE）停止 PM2 失败；不按名称误停其他环境"
    timeout 30s "$PM2_BIN" save >/dev/null 2>&1 || true
fi

# 已有容器先停后改名保留，失败时可恢复；新容器成功后才删除旧容器。
if docker inspect "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1; then
    docker stop --time 30 "$FUXI_CTRL_CONTAINER" >/dev/null 2>&1 || true
    docker rm -f "${FUXI_CTRL_CONTAINER}-prev" >/dev/null 2>&1 || true
    docker rename "$FUXI_CTRL_CONTAINER" "${FUXI_CTRL_CONTAINER}-prev"
    CTRL_PREV="${FUXI_CTRL_CONTAINER}-prev"
fi
if docker inspect "$FUXI_WEB_CONTAINER" >/dev/null 2>&1; then
    docker stop --time 20 "$FUXI_WEB_CONTAINER" >/dev/null 2>&1 || true
    docker rm -f "${FUXI_WEB_CONTAINER}-prev" >/dev/null 2>&1 || true
    docker rename "$FUXI_WEB_CONTAINER" "${FUXI_WEB_CONTAINER}-prev"
    WEB_PREV="${FUXI_WEB_CONTAINER}-prev"
fi

# 旧服务已停、新容器未起：此刻的 DB 快照是 last_seen 的真实基线。
# 用镜像里的 pymysql 查询（host network 才能到 127.0.0.1:3307）；不输出秘密。
db_baseline_json() {
    docker run --rm -i --network host --user "$RUN_UID:$RUN_GID" \
        -v "$FUXI_CTRL_ENV:/app/FuxiYu_CtrKernel/.env:ro" \
        --entrypoint python "$FUXI_CTRL_IMAGE:$FUXI_RELEASE_TAG" - <<'PY'
import json
import os
import sys

import pymysql
from dotenv import load_dotenv
from sqlalchemy.engine.url import make_url

load_dotenv("/app/FuxiYu_CtrKernel/.env", override=True)
url = os.environ.get("DATABASE_URL")
if url:
    parsed = make_url(url)
    host = parsed.host or "127.0.0.1"
    port = parsed.port or 3306
    user = parsed.username
    password = parsed.password
    database = parsed.database
else:
    host = os.environ.get("SQLURL", "127.0.0.1")
    port = int(os.environ.get("SQLPORT", "3306"))
    user = os.environ.get("SQLUSER")
    password = os.environ.get("SQLPASSWORD")
    database = os.environ.get("SQLNAME", "fuxi_next")

try:
    conn = pymysql.connect(
        host=host,
        port=port,
        user=user,
        password=password,
        database=database,
        charset="utf8mb4",
        connect_timeout=5,
        cursorclass=pymysql.cursors.DictCursor,
    )
    with conn.cursor() as cursor:
        cursor.execute("SELECT UTC_TIMESTAMP() AS db_now")
        db_now = cursor.fetchone()["db_now"]
        cursor.execute(
            "SELECT id, machine_ip, machine_status, is_maintenance, last_seen_at "
            "FROM machines"
        )
        rows = cursor.fetchall()
    conn.close()
    payload = {
        "db_now": str(db_now),
        "machines": [
            {
                "id": int(row["id"]),
                "machine_ip": row["machine_ip"],
                "machine_status": str(row["machine_status"]),
                "is_maintenance": bool(row["is_maintenance"]),
                "last_seen_at": str(row["last_seen_at"]) if row["last_seen_at"] else None,
            }
            for row in rows
        ],
    }
    print(json.dumps(payload, ensure_ascii=False))
except Exception as exc:
    print(f"db-baseline-failed: {type(exc).__name__}", file=sys.stderr)
    sys.exit(1)
PY
}

baseline_file="$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG/db-baseline.json"
db_baseline_json > "$baseline_file" || die "无法取得切换前 last_seen 基线"
chmod 600 "$baseline_file"
log "已记录切换前 last_seen 基线（600）"

wait_port_free() {
    local port=$1 i
    for i in $(seq 1 30); do
        if ! ss -H -ltn "sport = :$port" 2>/dev/null | grep -q .; then
            return 0
        fi
        sleep 1
    done
    die "端口 $port 在 30s 内未释放"
}

wait_port_free "$FUXI_CTRL_PORT"
wait_port_free "$FUXI_WEB_PORT"

# ── 5. 启动容器（host network；沿用 127.0.0.1 与 5000/5173）─────────────────

log "启动 Ctrl 容器 $FUXI_CTRL_CONTAINER"
docker run -d --init \
    --name "$FUXI_CTRL_CONTAINER" \
    --network host \
    --restart unless-stopped \
    --stop-timeout 30 \
    --user "$RUN_UID:$RUN_GID" \
    --label "org.opencontainers.image.revision=$FUXI_CTRL_SHA" \
    --label "fuxi.release=$FUXI_RELEASE_TAG" \
    -e "FUXI_LOCAL_NODE_IPS=$FUXI_LOCAL_NODE_IPS" \
    -v "$FUXI_CTRL_RUNTIME/certs:/app/FuxiYu_CtrKernel/certs:rw" \
    -v "$FUXI_CTRL_RUNTIME/pinned_certs:/app/FuxiYu_CtrKernel/pinned_certs:rw" \
    -v "$FUXI_CTRL_RUNTIME/logs:/app/FuxiYu_CtrKernel/logs:rw" \
    -v "$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG:/deploy-meta:ro" \
    -v "$FUXI_CTRL_ENV:/app/FuxiYu_CtrKernel/.env:ro" \
    "$FUXI_CTRL_IMAGE:$FUXI_RELEASE_TAG" >/dev/null
CTRL_NEW_STARTED=1

log "启动 Web 容器 $FUXI_WEB_CONTAINER"
docker run -d --init \
    --name "$FUXI_WEB_CONTAINER" \
    --network host \
    --restart unless-stopped \
    --stop-timeout 20 \
    --user "$RUN_UID:$RUN_GID" \
    --label "org.opencontainers.image.revision=$FUXI_WEB_SHA" \
    --label "fuxi.release=$FUXI_RELEASE_TAG" \
    -v "$FUXI_WEB_RUNTIME/certs:/app/certs:ro" \
    -v "$FUXI_WEB_ENV:/app/.env:ro" \
    "$FUXI_WEB_IMAGE:$FUXI_RELEASE_TAG" >/dev/null
WEB_NEW_STARTED=1

# ── 6. 真实验证 ────────────────────────────────────────────────────────────

http_code() {
    curl -sk --noproxy '*' --max-time 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null || true
}

wait_http() {
    local url=$1 expected=$2 i code
    for i in $(seq 1 90); do
        code=$(http_code "$url")
        if [ "$code" = "$expected" ]; then
            return 0
        fi
        sleep 2
    done
    return 1
}

docker inspect -f '{{.State.Running}}' "$FUXI_CTRL_CONTAINER" | grep -qx true \
    || die "Ctrl 容器启动后未保持运行"
docker inspect -f '{{.State.Running}}' "$FUXI_WEB_CONTAINER" | grep -qx true \
    || die "Web 容器启动后未保持运行"

log "验证 Ctrl HTTPS 5000"
wait_http "https://127.0.0.1:$FUXI_CTRL_PORT/docs" 200 \
    || die "Ctrl /docs 180s 内未返回 200"

log "验证 Web HTTPS 5173 与同源 /api"
wait_http "https://127.0.0.1:$FUXI_WEB_PORT/" 200 \
    || die "Web 首页 180s 内未返回 200"
api_code=""
for _i in $(seq 1 30); do
    api_code=$(http_code "https://127.0.0.1:$FUXI_WEB_PORT/api/users/me/permissions")
    [ "$api_code" = 401 ] && break
    sleep 2
done
[ "$api_code" = 401 ] \
    || die "Web /api 代理未返回 401（实际 $api_code；Ctrl 连接或认证语义异常）"
[ "$(http_code "https://127.0.0.1:$FUXI_WEB_PORT/apix")" != 200 ] \
    || die "Web 把 /apix 错误转发/当成了 API"

web_asset=$(curl -fsSk --noproxy '*' --max-time 10 "https://127.0.0.1:$FUXI_WEB_PORT/" \
    | grep -oE '/assets/[^" ]+\.js' | head -n 1 || true)
[ -n "$web_asset" ] || die "Web 首页未引用构建后的 /assets/*.js"
curl -fsSk --noproxy '*' --max-time 10 "https://127.0.0.1:$FUXI_WEB_PORT$web_asset" >/dev/null \
    || die "Web 静态资源不可访问：$web_asset"

log "验证镜像 revision label"
[ "$(docker inspect -f '{{ index .Config.Labels "org.opencontainers.image.revision" }}' "$FUXI_CTRL_CONTAINER")" = "$FUXI_CTRL_SHA" ] \
    || die "运行中 Ctrl 容器 revision label 与 Ctrl SHA 不一致"
[ "$(docker inspect -f '{{ index .Config.Labels "org.opencontainers.image.revision" }}' "$FUXI_WEB_CONTAINER")" = "$FUXI_WEB_SHA" ] \
    || die "运行中 Web 容器 revision label 与 Web SHA 不一致"

log "验证 WSS 子进程"
docker exec -i "$FUXI_CTRL_CONTAINER" python - <<'PY' || die "Ctrl 容器内未找到 Node 链路子进程"
import os
import sys

needle = b"FuxiYu_CtrKernel.run_node_links"
for pid in os.listdir("/proc"):
    if not pid.isdigit():
        continue
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as handle:
            cmdline = handle.read()
    except OSError:
        continue
    if needle in cmdline:
        print("wss-child-running")
        sys.exit(0)
sys.exit(1)
PY

log "验证其他 Node last_seen 推进（排除 230/loopback）与维护态保留"
last_seen_result=$(docker exec -i "$FUXI_CTRL_CONTAINER" python - <<'PY'
import json
import os
import sys
import time
from datetime import datetime

import pymysql
from dotenv import load_dotenv
from sqlalchemy.engine.url import make_url

baseline_path = "/deploy-meta/db-baseline.json"
try:
    with open(baseline_path, "r", encoding="utf-8") as handle:
        baseline = json.load(handle)
    threshold = datetime.fromisoformat(str(baseline["db_now"]))
except Exception as exc:
    print(f"baseline-read-failed: {type(exc).__name__}", file=sys.stderr)
    sys.exit(1)
baseline_maint = {
    int(row["id"])
    for row in baseline.get("machines", [])
    if bool(row.get("is_maintenance"))
}
local_ips = {
    value.strip()
    for value in os.environ.get(
        "FUXI_LOCAL_NODE_IPS", "127.0.0.1,::1,localhost,192.168.5.230"
    ).split(",")
    if value.strip()
}

load_dotenv("/app/FuxiYu_CtrKernel/.env", override=True)
url = os.environ.get("DATABASE_URL")
if url:
    parsed = make_url(url)
    host = parsed.host or "127.0.0.1"
    port = parsed.port or 3306
    user = parsed.username
    password = parsed.password
    database = parsed.database
else:
    host = os.environ.get("SQLURL", "127.0.0.1")
    port = int(os.environ.get("SQLPORT", "3306"))
    user = os.environ.get("SQLUSER")
    password = os.environ.get("SQLPASSWORD")
    database = os.environ.get("SQLNAME", "fuxi_next")

try:
    conn = pymysql.connect(
        host=host,
        port=port,
        user=user,
        password=password,
        database=database,
        charset="utf8mb4",
        connect_timeout=5,
        cursorclass=pymysql.cursors.DictCursor,
        autocommit=True,
    )
except Exception as exc:
    print(f"db-connect-failed: {type(exc).__name__}", file=sys.stderr)
    sys.exit(1)

last_result = {"advanced": 0, "missing_maint": 0, "nonlocal": 0, "rows": 0}
for _ in range(120):
    try:
        conn.ping(reconnect=True)
        with conn.cursor() as cursor:
            cursor.execute(
                "SELECT id, machine_ip, machine_status, is_maintenance, last_seen_at "
                "FROM machines"
            )
            rows = cursor.fetchall()
    except Exception as exc:
        print(f"db-query-failed: {type(exc).__name__}", file=sys.stderr)
        sys.exit(1)

    nonlocal_rows = [
        row for row in rows if str(row["machine_ip"]) not in local_ips
    ]
    advanced = [
        row
        for row in nonlocal_rows
        if row["last_seen_at"] is not None
        and row["last_seen_at"] > threshold
    ]
    current_maint = {int(row["id"]) for row in rows if bool(row["is_maintenance"])}
    missing_maint = baseline_maint - current_maint
    last_result = {
        "advanced": len(advanced),
        "missing_maint": len(missing_maint),
        "nonlocal": len(nonlocal_rows),
        "rows": len(rows),
    }
    if advanced and not missing_maint:
        conn.close()
        print(
            "advanced={advanced} maintenance_preserved={maint} nonlocal={nonlocal_count} total={rows}".format(
                advanced=len(advanced),
                maint=len(baseline_maint),
                nonlocal_count=len(nonlocal_rows),
                rows=len(rows),
            )
        )
        sys.exit(0)
    time.sleep(5)

conn.close()
print(
    "advanced=0 maintenance_missing={missing} nonlocal={nonlocal_count} total={rows}".format(
        missing=last_result["missing_maint"],
        nonlocal_count=last_result["nonlocal"],
        rows=last_result["rows"],
    )
)
sys.exit(1)
PY
) || die "其他 Node last_seen 未在 600s 内推进，或 MAINTENANCE 状态未保留"
printf '%s\n' "$last_seen_result"
advanced_count=$(printf '%s\n' "$last_seen_result" | sed -n 's/.*advanced=\([0-9][0-9]*\).*/\1/p')
[ -n "$advanced_count" ] && [ "$advanced_count" -ge 1 ] \
    || die "未验证到其他 Node 的 last_seen 推进"

# ── 7. 成功收尾与记录 ──────────────────────────────────────────────────────

if [ -n "$CTRL_PREV" ]; then
    docker rm -f "$CTRL_PREV" >/dev/null 2>&1 || true
fi
if [ -n "$WEB_PREV" ]; then
    docker rm -f "$WEB_PREV" >/dev/null 2>&1 || true
fi

record="$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG/deploy-record.txt"
{
    printf 'release_tag=%s\n' "$FUXI_RELEASE_TAG"
    printf 'deployed_at_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'ctrl_sha=%s\n' "$FUXI_CTRL_SHA"
    printf 'web_sha=%s\n' "$FUXI_WEB_SHA"
    printf 'ctrl_image=%s\n' "$(docker inspect -f '{{.Image}}' "$FUXI_CTRL_CONTAINER")"
    printf 'web_image=%s\n' "$(docker inspect -f '{{.Image}}' "$FUXI_WEB_CONTAINER")"
    printf 'ctrl_container=%s\n' "$(docker inspect -f '{{.Id}}' "$FUXI_CTRL_CONTAINER")"
    printf 'web_container=%s\n' "$(docker inspect -f '{{.Id}}' "$FUXI_WEB_CONTAINER")"
    printf 'last_seen_progress=%s\n' "$last_seen_result"
    printf 'last_seen_advanced=%s\n' "$advanced_count"
    printf 'baseline_file=%s\n' "$baseline_file"
    printf 'old_ctrl_unit=%s\n' "${CTRL_UNIT:-<none>}"
    printf 'old_web_pm2=%s\n' "$FUXI_WEB_PM2_NAME"
    printf 'old_web_pm2_id=%s\n' "${WEB_PM2_ID:-<none>}"
    printf 'old_web_pm2_source=%s\n' "${WEB_PM2_SOURCE:-<none>}"
} > "$record"
chmod 644 "$record"

DEPLOY_OK=1
log "部署完成：$FUXI_RELEASE_TAG（Ctrl=$FUXI_CTRL_SHA Web=$FUXI_WEB_SHA，other_node_last_seen_advanced=$advanced_count）"
log "记录：$record"
