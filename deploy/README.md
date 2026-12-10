# FuxiYu next 容器部署（230）

本目录只包含部署 230 next 环境的脚本，不包含任何秘密值。镜像、容器、网络与
Jenkins 流水线的边界见 Ctrl 仓 `openspec/changes/containerize-next-cicd-and-mysql/`。

## 拓扑

| 组件 | 运行方式 | 端口/网络 |
|---|---|---|
| Ctrl | 单副本 Docker，入口 `python run.py` | Linux host network，127.0.0.1:5000；保留 WSS 子进程与调度 |
| Web | 单副本 Docker，入口 `node scripts/start.mjs` | Linux host network，0.0.0.0:5173；同源 `/api` → 127.0.0.1:5000 |
| MySQL | 既有 `fuxi-next-mysql` 容器 | bridge，仅 127.0.0.1:3307 |
| 其他机器 Node | 保持原 systemd/宿主运行 | 不容器化；230 Node 已按授权退役 |

旧 Ctrl systemd 单元由父代理做一次性 `stop` + `disable`（需要 sudo，本脚本不调用
sudo、不写 sudoers）；脚本只停止 next Web 的 PM2 进程 `FuxiYu`，不停止 Node、
3306 MySQL 或其他环境。旧 Ctrl 单元优先按 `WorkingDirectory` 等于
`/home/wyw/FuxiYu_Next/FuxiYu_CtrKernel` 识别，`ExecStart` 可只是 `python run.py`；
如需覆盖，设置 `FUXI_CTRL_UNIT`。非交互 SSH 的 PATH 可能没有 PM2，脚本会加载
已有 nvm/npm 全局路径，并按 `name=FuxiYu` + `pm_cwd` 精确定位，不固定 Node 版本。

## 前置条件

1. Phase A 已完成：`fuxi-next-mysql` 正在运行，`127.0.0.1:3307` 可连接。
2. 现有身份材料在原路径：
   - Ctrl：`certs/ctrl.pem`、`certs/ctrl-key.pem`、`certs/ctrl_ca.pem`、
     `certs/ctrl_ca-key.pem`、`certs/internal_token`。首次 seed 复制到
     `cicd/runtime/ctrl/certs` 并收紧 0600；之后运行时副本即权威，不再被旧仓库
     覆盖；原文件保持 664 不变，容器只挂副本。
   - Web：`certs/web.pem`、`certs/web-key.pem`。首次 seed 复制到
     `cicd/runtime/web/certs`（0600），之后复用；容器只读挂载副本。
3. 首次发布前准备 600 的 Ctrl 配置来源：`/home/wyw/FuxiYu_Next/FuxiYu_CtrKernel/.env`
   或预置的 `/home/wyw/FuxiYu_Next/cicd/env/ctrl.env`。首次 seed 后
   `cicd/env/ctrl.env` 即权威，后续发布不再读旧源码 `.env`；旧仓库可清理。
4. Web `web.env` 首次由脚本生成，之后同样复用；只含 `CTRL_IP=127.0.0.1`、
   `CTRL_PORT=5000`、`CTRL_SCHEME=https`、`WEB_PORT=5173` 等非秘密配置。
5. `systemctl stop/disable` 已由父代理完成；脚本会检查旧单元不是 active 且不是
   enabled，否则直接失败，不尝试 sudo。
6. Web PM2 由脚本按 name + `pm_cwd` 识别，并读取实际 `pm_id`；`pm2 jlist` 最多等
   10s，只有超时/坏 JSON 才回退 `~/.pm2/dump.pm2`。停止和失败回滚都按 `pm_id`
   操作，且继续校验 cwd，避免同名其他环境被误停；jlist 明确无匹配时不使用过期
   dump。
7. Jenkins 凭据 `fuxi-230-deploy-key`（现有 230 SSH key 由人工导入；可复用，
   不新增分发系统）。Jenkins 不需要 Docker，也不挂 `docker.sock`。

## 凭据与 Node 首次接入

- 已运行的 Ctrl 直接复用 `cicd/runtime/ctrl/certs` 中的 CA、证书、私钥和
  `internal_token`；容器重建不重新签发。全新部署沿用应用既有的缺失生成机制。
- 新 Node 首次注册前，将 **CA 公钥**
  `cicd/runtime/ctrl/certs/ctrl_ca.pem` 放到该 Node 的 `NODE_CTRL_CA_FILE` 路径。
  CA 私钥留在 Ctrl；注册接口随后按现有流程建立 uid/pin，不另建分发系统。
- SMTP 授权码从邮件服务商人工取得，写入目标机 `cicd/env/ctrl.env` 对应配置；
  Jenkins 的 230 SSH 私钥放在凭据 `fuxi-230-deploy-key`，Git 访问使用既有
  `github-token`。密钥不写入镜像、源码或控制台。

## 手动执行

```bash
FUXI_RELEASE_TAG=b1 \
FUXI_CTRL_SHA=<40位 Ctrl commit> \
FUXI_WEB_SHA=<40位 Web commit> \
FUXI_WEB_SRC=/home/wyw/FuxiYu_Next/cicd/releases/b1/web \
bash /home/wyw/FuxiYu_Next/cicd/releases/b1/ctrl/deploy/deploy-next.sh
```

可选变量：`FUXI_CTRL_SRC`（默认脚本上一级）、`FUXI_CTRL_HOME`、`FUXI_WEB_HOME`、
`FUXI_DEPLOY_ROOT`、`FUXI_CTRL_UNIT`、`FUXI_CTRL_ENV`、`FUXI_PYTHON_IMAGE`、
`FUXI_NODE_IMAGE`、`FUXI_PIP_INDEX_URL`、`FUXI_NPM_REGISTRY`。`FUXI_PIP_INDEX_URL`
默认使用已验证的 Tsinghua 源；其余用于目标机可用的基础镜像/包镜像源，均非秘密。
不要把秘密放进命令行或环境变量；秘密只放在
目标机 600 文件。

## 脚本行为

1. 预检源码/Dockerfile、四件 Ctrl 身份材料、Web 证书、MySQL 容器与 3307、
   Docker/systemctl/curl/ss。
2. 生成并校验 600 env；有 `DATABASE_URL` 时解析并确认 scheme 为 MySQL、
   host **127.0.0.1**、port **3307**、database **fuxi_next**（用户名必须存在；
   既有账号允许空口令）；无 URL 时逐项校验 `SQLURL=127.0.0.1`、`SQLPORT=3307`、
   `SQLNAME=fuxi_next`，`SQLUSER` 字段存在且非空，`SQLPASSWORD` 字段存在并允许空值。
   不匹配直接失败，不用默认值掩盖；解析错误不输出含秘密 URL。
3. 在 230 本机 `docker build` 两个镜像，打 `org.opencontainers.image.revision`
   label 与 `org.opencontainers.image.version`；检查镜像内没有 `.env`、`*.db`、
   证书/私钥/pin/日志，检查 `Config.Env` 不含秘密键（只输出存在性）。
4. 首次缺失时从旧仓库 seed 身份材料到运行时目录（0600，原 664 不动），之后复用
   运行时副本；停 Web PM2；已有容器改名保留。释放 5000/5173 后以 host network
   启动新容器，证书/pin/日志挂运行时副本，Web 证书只读。
5. 停旧服务后、起新容器前记录 DB 基线；真实验证：Ctrl `/docs` 200；Web `/` 200；
   `/api/users/me/permissions` 401；`/apix` 不被代理；真实 `/assets/*.js` 可访问；
   运行容器 label 等于两个 SHA；容器内存在 `run_node_links` 子进程；至少一台
   非 230/loopback Node 的 `last_seen_at` 在基线后推进（维护中的 Node 心跳推进
   也计入），且切换前的 `is_maintenance` 集合仍单独保留校验；不修改 Node 状态。
6. 成功写 `releases/<tag>/deploy-record.txt`（tag、双 SHA、镜像 ID、容器 ID、
   last_seen 推进数、维护态保留数、旧 PM2 id/source）。失败时删除新容器并恢复旧容器/PM2，退出非 0；
   首次从 systemd 切换时旧单元已由父代理停用，脚本没有 sudo，不能重启它。
   不把失败标成成功，也不打印容器日志内容（避免秘密进入构建日志）。

## 失败排查

- 构建/启动失败：在 230 执行 `docker logs --tail 100 fuxi-next-ctrl` 或
  `fuxi-next-web`，只把必要行带回，不复制 env/证书内容。
- `/api` 非 401：检查 Ctrl 是否监听 5000、Web 是否以 `CTRL_IP=127.0.0.1`
  访问；不要改 Web 的裸 IP 校验。
- 其他 Node `last_seen` 未推进：检查 Node 服务、Ctrl `logs/ctrl.log` 与 3307 上的
  `SHOW PROCESSLIST`；维护中的 Node 心跳也应推进，另查维护集合是否被意外改动。
  不要通过跳过检查让流水线变绿。
- 回滚：脚本已尝试恢复旧容器及按 `pm_id` 恢复旧 PM2；如失败，按
  `deploy-record.txt` 的旧单元/PM2 id 人工恢复，先评估 3307 上的新写入。
