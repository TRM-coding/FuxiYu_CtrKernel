// FuxiYu Ctrl/Web 完整 CICD（230 next 环境）
//
// 结构（顺序不可调换）：
//   检出双仓并记录 SHA → Ctrl 安全检查 → Web 检查/测试/构建 → 打包源码 →
//   SSH 传到 230 → 目标机构建两个真实镜像 → 停旧 next 服务 → 启动容器 → 真实验证
//
// 关键边界：
//   - Jenkins 本身没有 docker.sock，也不假设有 Docker；镜像在 230 上构建和运行。
//   - 只发 Ctrl/Web 的 chester-next；只更新 230 next，不动 Node/3306/其他环境。
//   - 本文件不含任何秘密值；SSH key 由 Jenkins 凭据提供，应用秘密只来自目标机 600 env。
//   - 不做模拟部署、不跳过检查；任一步失败即非 0，验证失败不得标成功。
//   - 数据库迁移是 Phase A 的独立操作，不在本流水线内执行。
//   - Ctrl 测试使用 pipeline 自管的 Python 3.10（uv 下载到独立 cache），不使用
//     Jenkins 自带的 3.11 冒充；Web 按原 baseline 跑 Node 20.19/22/26。
//   - 工具链只写工作区 .ci-cache，不改 Pandora 全局 Jenkins 配置。
//
// 运行前提（由父代理/运维一次性接线）：
//   1. Jenkins 凭据 `fuxi-230-deploy-key` 导入 230 的 SSH 私钥（可复用现有 230 key；
//      如实际 ID 不同，改本文件两个 sshagent(credentials: [...]) 的 ID，不要写私钥）。
//   2. 目标机已有 `/home/wyw/FuxiYu_Next/cicd/env/ctrl.env` 或 Ctrl `.env` 源文件；
//      fuxi-next-mysql 已运行并只监听 127.0.0.1:3307（Phase A 完成）。
//   3. Ctrl/Web 两个仓库的 chester-next 已包含本 Jenkinsfile 与 Dockerfile。

pipeline {
    agent any

    environment {
        BRANCH            = 'chester-next'
        CTRL_REPO         = 'https://github.com/TRM-coding/FuxiYu_CtrKernel.git'
        WEB_REPO          = 'https://github.com/TRM-coding/FuxiYu_Web.git'
        WEB_CREDENTIAL_ID = 'github-token'

        DEPLOY_HOST       = '192.168.5.230'
        DEPLOY_USER       = 'wyw'
        DEPLOY_ROOT       = '/home/wyw/FuxiYu_Next/cicd'

        CTRL_CONTAINER    = 'fuxi-next-ctrl'
        WEB_CONTAINER     = 'fuxi-next-web'
        WEB_PORT          = '5173'

        // CI 专属工具链下载源（不改宿主/其他任务）；已验证可用的快源。
        PIP_INDEX_URL     = 'https://pypi.tuna.tsinghua.edu.cn/simple'
        UV_INDEX_URL      = 'https://pypi.tuna.tsinghua.edu.cn/simple'
        UV_DEFAULT_INDEX  = 'https://pypi.tuna.tsinghua.edu.cn/simple'
        UV_PYTHON_INSTALL_MIRROR = 'https://mirrors.nju.edu.cn/github-release/astral-sh/python-build-standalone'
        UV_SYSTEM_CERTS   = '1'
        NODE_DIST_BASE    = 'https://npmmirror.com/mirrors/node'
        CI_FAST_NO_PROXY  = 'pypi.tuna.tsinghua.edu.cn,npmmirror.com,cdn.npmmirror.com,mirrors.nju.edu.cn'
    }

    options {
        timestamps()
        // 部署不可并发：两个构建同时跑会互相覆盖 230 上的 next 容器。
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '30'))
        timeout(time: 90, unit: 'MINUTES')
    }

    stages {

        stage('检出并记录版本') {
            steps {
                script {
                    env.CTRL_SHA = sh(returnStdout: true, script: 'git rev-parse HEAD').trim()
                    env.RELEASE_TAG = "b${env.BUILD_NUMBER}"
                }

                dir('web') {
                    checkout([
                        $class: 'GitSCM',
                        branches: [[name: "*/${env.BRANCH}"]],
                        doGenerateSubmoduleConfigurations: false,
                        extensions: [
                            [$class: 'CloneOption',
                             depth: 1,
                             shallow: true,
                             noTags: true,
                             honorRefspec: true],
                            [$class: 'CleanBeforeCheckout']
                        ],
                        submoduleCfg: [],
                        userRemoteConfigs: [[
                            url: env.WEB_REPO,
                            credentialsId: env.WEB_CREDENTIAL_ID,
                            refspec: "+refs/heads/${env.BRANCH}:refs/remotes/origin/${env.BRANCH}"
                        ]]
                    ])
                }

                script {
                    env.WEB_SHA = sh(returnStdout: true, script: 'git -C web rev-parse HEAD').trim()
                }

                sh '''
                    set +x
                    set -eu
                    test -n "$CTRL_SHA"
                    test -n "$WEB_SHA"
                    echo "release=$RELEASE_TAG ctrl=$CTRL_SHA web=$WEB_SHA"
                '''
            }
        }

        stage('Ctrl 安全检查 (Python 3.10)') {
            steps {
                sh '''
                    set +x
                    set -eu
                    export NO_PROXY="${NO_PROXY:+$NO_PROXY,}$CI_FAST_NO_PROXY"
                    export no_proxy="$NO_PROXY"
                    cd "$WORKSPACE"
                    CACHE="$WORKSPACE/.ci-cache"
                    mkdir -p "$CACHE/uv-venv" "$CACHE/python" "$CACHE/uv-cache" reports
                    if [ ! -x "$CACHE/uv-venv/bin/uv" ]; then
                        timeout 120s python3 -m venv "$CACHE/uv-venv"
                        timeout 300s "$CACHE/uv-venv/bin/python" -m pip install --upgrade pip --index-url "$PIP_INDEX_URL"
                        timeout 300s "$CACHE/uv-venv/bin/python" -m pip install uv --index-url "$PIP_INDEX_URL"
                    fi
                    export UV_PYTHON_INSTALL_DIR="$CACHE/python"
                    export UV_CACHE_DIR="$CACHE/uv-cache"
                    timeout 600s "$CACHE/uv-venv/bin/uv" python install 3.10 \
                        --mirror "$UV_PYTHON_INSTALL_MIRROR"
                    rm -rf .ci-venv
                    timeout 120s "$CACHE/uv-venv/bin/uv" venv --python 3.10 .ci-venv
                    timeout 900s "$CACHE/uv-venv/bin/uv" pip install --python .ci-venv/bin/python \
                        --index-url "$UV_INDEX_URL" -r requirements.txt

                    .ci-venv/bin/python --version
                    .ci-venv/bin/python -c 'import sys; assert sys.version_info[:2] == (3, 10), sys.version'

                    # Jenkins 工作区名 Fuxi-Next-CICD 不是合法包名；为当前 checkout
                    # 建立 FuxiYu_CtrKernel 包入口（符号链接，不复制、不改源码），
                    # 让 test/ 的相对导入按 FuxiYu_CtrKernel.test 解析。
                    ln -sfn . "$WORKSPACE/FuxiYu_CtrKernel"
                    timeout 1800s env \
                    PYTHONPATH="$WORKSPACE" \
                    DISABLE_BACKGROUND_TASKS=1 \
                    DATABASE_URL=sqlite:///:memory: \
                    LONG_TERM_CONTAINER_LIMIT=1 \
                    CONTAINER_CLEANUP_AFTER_DAYS=7 \
                    CONTAINER_CLEANUP_REMINDER_HOURS=72,24,12 \
                    .ci-venv/bin/python -m pytest FuxiYu_CtrKernel/test \
                        -m "not integration and not legacy" \
                        --cov --cov-report=term-missing --cov-report=xml:reports/coverage.xml --cov-report=html:reports/htmlcov \
                        --junitxml=reports/pytest.xml
                '''
            }
        }

        stage('Web 检查与多版本测试') {
            steps {
                sh '''
                    set +x
                    set -eu
                    export NO_PROXY="${NO_PROXY:+$NO_PROXY,}$CI_FAST_NO_PROXY"
                    export no_proxy="$NO_PROXY"
                    CACHE="$WORKSPACE/.ci-cache/node"
                    mkdir -p "$CACHE"

                    for version in 20.19.0 22.23.3 26.8.1; do
                        dest="$CACHE/v$version"
                        if [ ! -x "$dest/bin/node" ]; then
                            archive="$CACHE/node-v$version-linux-x64.tar.gz"
                            if [ ! -s "$archive" ]; then
                                tmp="$archive.tmp.$$"
                                curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 \
                                    "${NODE_DIST_BASE%/}/v$version/node-v$version-linux-x64.tar.gz" \
                                    -o "$tmp"
                                mv "$tmp" "$archive"
                            fi
                            mkdir -p "$dest"
                            timeout 120s tar -xzf "$archive" -C "$dest" --strip-components=1 \
                                || { rm -f "$archive"; exit 1; }
                        fi
                        (
                            cd web
                            export PATH="$dest/bin:$PATH"
                            echo "Web checks with Node $(node --version)"
                            timeout 900s npm ci --no-audit --no-fund
                            timeout 1800s npm test
                            timeout 600s npm run build
                        )
                    done

                    (
                        cd web
                        export PATH="$CACHE/v22.23.3/bin:$PATH"
                        timeout 300s npm run lint
                    )
                '''
            }
        }

        stage('打包源码并检查秘密') {
            steps {
                sh '''
                    set +x
                    set -eu
                    rm -rf dist-pkgs
                    mkdir -p dist-pkgs
                    git archive --format=tar.gz --output=dist-pkgs/fuxi-ctrl-src.tar.gz HEAD
                    git -C web archive --format=tar.gz \
                        --output="$WORKSPACE/dist-pkgs/fuxi-web-src.tar.gz" HEAD

                    for archive in dist-pkgs/fuxi-ctrl-src.tar.gz dist-pkgs/fuxi-web-src.tar.gz; do
                        test -s "$archive"
                        # 明确排除清单：跟踪文件里不得出现环境文件、私钥/证书、数据库。
                        # .env.example 是唯一允许的模板，不能把模板误判成秘密。
                        env_hits=$(tar -tzf "$archive" | grep -E '(^|/)\\.env($|\\.)' || true)
                        if [ -n "$env_hits" ] \
                            && printf '%s\n' "$env_hits" | grep -vqE '(^|/)\\.env\\.example$'; then
                            echo "source archive contains forbidden env file: $archive" >&2
                            exit 1
                        fi
                        if tar -tzf "$archive" | grep -Eq '(^|/)(certs|pinned_certs)/[^/]+\\.(pem|key)$|(^|/)[^/]+\\.(db|sqlite|sqlite3)$'; then
                            echo "source archive contains forbidden secret-like file: $archive" >&2
                            exit 1
                        fi
                    done
                '''
            }
        }

        stage('部署到 230 next') {
            steps {
                sshagent(credentials: ['fuxi-230-deploy-key']) {
                    sh '''
                        set +x
                        set -eu
                        release="$DEPLOY_ROOT/releases/$RELEASE_TAG"

                        ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
                            "$DEPLOY_USER@$DEPLOY_HOST" "mkdir -p '$release'"

                        scp -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
                            dist-pkgs/fuxi-ctrl-src.tar.gz dist-pkgs/fuxi-web-src.tar.gz \
                            "$DEPLOY_USER@$DEPLOY_HOST:$release/"

                        ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
                            "$DEPLOY_USER@$DEPLOY_HOST" \
                            "FUXI_DEPLOY_ROOT='$DEPLOY_ROOT' FUXI_RELEASE_TAG='$RELEASE_TAG' \
                             FUXI_CTRL_SHA='$CTRL_SHA' FUXI_WEB_SHA='$WEB_SHA' bash -s" <<'REMOTE'
                            set -eu
                            cd "$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG"
                            rm -rf ctrl web
                            mkdir ctrl web
                            tar -xzf fuxi-ctrl-src.tar.gz -C ctrl
                            tar -xzf fuxi-web-src.tar.gz -C web
                            FUXI_CTRL_SRC="$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG/ctrl" \
                            FUXI_WEB_SRC="$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG/web" \
                            bash "$FUXI_DEPLOY_ROOT/releases/$FUXI_RELEASE_TAG/ctrl/deploy/deploy-next.sh"
REMOTE
                    '''
                }
            }
        }

        stage('部署后真实复核') {
            steps {
                sshagent(credentials: ['fuxi-230-deploy-key']) {
                    sh '''
                        set +x
                        set -eu

                        web_code=$(curl --noproxy '*' -sk --max-time 15 -o /dev/null \
                            -w '%{http_code}' "https://$DEPLOY_HOST:$WEB_PORT/")
                        test "$web_code" = 200

                        api_code=$(curl --noproxy '*' -sk --max-time 15 -o /dev/null \
                            -w '%{http_code}' "https://$DEPLOY_HOST:$WEB_PORT/api/users/me/permissions")
                        test "$api_code" = 401

                        # 运行中容器的 revision label 必须对应本次两个 SHA。
                        ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
                            "$DEPLOY_USER@$DEPLOY_HOST" \
                            "docker inspect --format '{{json .Config.Labels}}' $CTRL_CONTAINER" \
                            | grep -Fq "$CTRL_SHA"
                        ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new \
                            "$DEPLOY_USER@$DEPLOY_HOST" \
                            "docker inspect --format '{{json .Config.Labels}}' $WEB_CONTAINER" \
                            | grep -Fq "$WEB_SHA"

                        echo "post-deploy verification passed: web=200 api=401 labels=ok"
                    '''
                }
            }
        }
    }

    post {
        always {
            junit testResults: 'reports/pytest.xml', allowEmptyResults: true
            archiveArtifacts(
                artifacts: 'dist-pkgs/*.tar.gz,reports/pytest.xml,reports/coverage.xml,reports/htmlcov/**',
                allowEmptyArchive: true
            )
        }
        failure {
            echo '流水线失败：后续阶段未执行；230 上的实际运行态以部署脚本输出与 deploy-record.txt 为准。'
        }
        success {
            echo "部署完成：Ctrl/Web revision labels 与两个源码 SHA 一致，release=${env.RELEASE_TAG}"
        }
    }
}
