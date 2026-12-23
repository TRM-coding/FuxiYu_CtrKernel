# Design

## Context

### 已确认事实

| 项 | 事实 |
|---|---|
| 230 连通性 | 已直连成功；本轮沿用已授权连接，不重复探测或 SSH。 |
| next 运行方式 | Ctrl 由 systemd 运行于 `/home/wyw/FuxiYu_Next/FuxiYu_CtrKernel`，使用 conda `fuxi-next` 的 Python 3.10；Node 在兄弟目录；Web 由 PM2 以 Node 22.23.4 运行。 |
| 宿主数据库 | MySQL 8.0.46，含 `fuxi` 与 `fuxi_next`；`fuxi_next` 25 张表、全 InnoDB、约 3.2MB、无 view/routine/event/trigger；宿主 3306 必须保留。 |
| 源账号 | `fuxi_app@127.0.0.1` 在 `fuxi_next.*` 与 `fuxi.*` 为 ALL，无 root/global 写；本次目标仅 `fuxi_next.*` ALL 足够；原 3306 用户与授权不改。 |
| 源元数据 | `E:\AI\Fuxi-backups\230-next\prep-20261210T093855Z`：`schema.sql`（25 表）、`counts.tsv`（25 行，合计 3510 条记录）、`grants.txt`、`meta.txt`。 |
| 目标卷/端口 | 230 上 3307 空闲；命名卷与容器均不存在；镜像已拉取，digest `sha256:133fbc9206e8b4e20a27fc0e89d39414628168d5cfbb7204002f930c3e57ed15`；根盘剩约 2.9GB；目标卷为 `/var/lib/docker` 命名卷。 |
| 源库变量 | 已确认 `utf8mb4`、`utf8mb4_0900_ai_ci`、`lower_case_table_names=0`、标准严格 `sql_mode`（manifest 有记录）。 |
| 备份与恢复验证 | 备份已下载到本机 `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z`；本机 MySQL 8.0.46 恢复后 25 表逐表精确行数全一致、`CHECK TABLE` 全 OK；报告为同目录 `restore-verification.json`；临时 SQL 容器与卷已删除。230 目标实例尚未恢复或切换。 |
| 迁移窗口 | next Ctrl 与写库旁挂已暂停；其他环境、Node、Web 及宿主 MySQL 保持运行。 |
| 磁盘 | `/data` 显示约 98 GiB 但访问/创建返回 EIO；Docker root 为 `/var/lib/docker`，位于健康根盘，当前约 2.9GB 空闲；不动 `/data`，不修盘。 |
| 镜像 | MySQL 镜像来自现有 swr 镜像源，tag `8.0.46`；本机已用 `mysqld --version` 证实；230 已拉取完成，digest `sha256:133fbc9206e8b4e20a27fc0e89d39414628168d5cfbb7204002f930c3e57ed15`。 |
| Jenkins | 复用现有 Jenkins，新增 `Fuxi-Next-CICD` 独立任务；只发 Ctrl/Web `chester-next`，只更新 230 的 next 环境。完整 CICD 实际接线；`pandora-jenkins-local` 已由父代理启动并验证管理 API，Fuxi 任务待接线。 |
| 本 goal 范围 | Phase A：数据库容器、导入、systemd 切库先完成；Phase B：Ctrl/Web 实际构建、部署、验收。Dockerfile/Jenkinsfile/deploy 由另一 DSH 负责，本计划不抢写。 |
| 网络与端口 | Ctrl/Web 使用 230 Linux host network，端口保持 5000/5173；MySQL 保留 bridge 并仅绑定 loopback 3307；不设固定 bridge IP，不封端口。 |
| 部署停止范围 | 只停止 next systemd Ctrl 与 next Web PM2；Node 与其他环境保持运行。 |
| Node 退役 | 数据库迁移及真实 Node 链路验收完成后，按用户授权退役 230 Node 及其业务容器/数据，其他机器 Node 保留；不得混淆新建 Ctrl/Web/MySQL 与 230 Node 业务容器。 |
| 密钥分发 | 首次 Node 的 `NODE_CTRL_CA_FILE` 必须预置 Ctrl CA 公钥；注册 API 只自动下发 uid/pin；CA 私钥永远留 Ctrl；SMTP 人工、Jenkins SSH 人工导入并可复用 230 key；不新增分发系统。复制材料后目标副本 0600；DB 迁移阶段不改原身份文件（Ctrl 原件 664，Web 原件 644/600）。 |
| 保留项 | 全部数据、会话、证书、app 现有权限；沿用现有 `SQLUSER`/`SQLPASSWORD`；复用现有 Node 注册与分发。 |
| 秘密边界 | 配置秘密不入镜像、Git 或构建日志。 |

### 待确认

| 项 | 需要确认的内容 | 不确认的后果 |
|---|---|---|
| systemd 配置 | 单元名、`EnvironmentFile`/`Environment` 的实际位置与重启方式。 | 改错文件或重启错单元。 |
| 现有身份材料 | Ctrl `certs/`、`pinned_certs/`、Web `certs/web.pem`、`web-key.pem` 的实际路径、属主与 SAN；Node 当前 `NODE_CTRL_CA_FILE` 必须已存在 Ctrl CA 公钥。 | 误换证书或 Node 断链。 |
| Jenkins 能力 | Docker 构建、SSH/分发、凭据、代理是否具备；Jenkins 已 running，CICD 接线由另一 DSH 负责。 | 流水线被写成不可执行形态。 |

## Goals / Non-Goals

**Goals:**

- 在 230 以容器运行 MySQL 8.0.46，命名卷持久化，仅绑定 loopback 3307，宿主 3306 及其他库不变。
- 用已恢复验证的备份完成导入与核验，在不改变现有 systemd 运行方式的前提下把 next 的数据库配置切到 3307；验收以 3307 为终态。
- 按阶段实际完成 Ctrl/Web 容器构建、完整 CICD 部署与验收；Ctrl 入口 `python run.py`，Web 入口 `node scripts/start.mjs`，230 使用 host network 保持 5000/5173。
- 明确配置/秘密来源与保存位置，保持现有证书、pin、Node 注册和 app 权限；其他机器 Node 保持原运行，不容器化；230 Node 在迁移验收后按授权退役。

**Non-Goals:**

- 不容器化 Node；其他机器 Node 保持原运行，230 Node 按授权退役。
- 不迁移或改动宿主 `fuxi` 库、3306、其他环境；不做旧 schema 兼容扩展。
- 不做镜像扫描/SBOM、性能调优、内存缩水或 `performance-schema=OFF`。
- 不新增规格 CI 检查器、自动回滚系统、额外监控、备份系统或密钥分发系统。
- 不重复父代理已完成的备份、恢复验证或 SSH 探测。
- 不新增每次运行的人工审批；Dockerfile/Jenkinsfile/deploy 由另一 DSH 负责，本计划不抢写。

## Decisions

### D1 分两阶段，先库后容器

- **Phase A（先完成）**：MySQL 容器 + 导入 + 切换 systemd next 应用。数据库是共享状态，先切换可让后续容器化复用同一数据源；失败时只需人工恢复配置。
- **Phase B（Phase A 后依次执行）**：Ctrl/Web 镜像、完整 CICD、实际部署与验收。Dockerfile/Jenkinsfile/deploy 由另一 DSH 接线；不增加每次人工审批。
- 不采用“先容器化 Ctrl/Web、再迁库”：会把两个变更叠加，且容器内无法直接复用现有 systemd 证书/pin 目录。Jenkins 基建可与 Phase A 并行准备，但部署在 Phase A 切库完成后进行。

### D2 MySQL 容器与切库

**版本与端口**

- 镜像固定 `mysql:8.0.46`，来自现有 swr 镜像源；230 已拉取完成，digest `sha256:133fbc9206e8b4e20a27fc0e89d39414628168d5cfbb7204002f930c3e57ed15`；不使用浮动的 `8.0` tag。
- MySQL 保留 bridge 网络，仅发布 `127.0.0.1:3307:3306`；宿主 3306 继续由现有 MySQL 使用，不停止、不改绑、不替换。
- 容器名建议 `fuxi-next-mysql`；3307 当前空闲，命名卷与容器均不存在；数据卷为命名卷 `fuxi-next-mysql-data`，落在 `/var/lib/docker`（健康根盘，约 2.9GB 空闲）。启动前确认空间足够镜像与数据；不使用 `/data`，不用绑定挂载。

**服务器变量**

- 按已确认值初始化：`utf8mb4`、`utf8mb4_0900_ai_ci`、`lower_case_table_names=0`、标准严格 `sql_mode`；启动后 `SHOW VARIABLES` 对照 `manifest.json` 的 `source_settings`，不额外关闭 `performance_schema`，不缩减缓冲池。
- 应用连接串保留 `charset=utf8mb4`；`config.py` 已有的 `SET time_zone='+00:00'` 继续生效。
- 导入后对比源 `schema.sql` 与目标 `SHOW CREATE TABLE`，覆盖 25 表及外键定义。

**账号**

- 源账号 `fuxi_app@127.0.0.1` 已核实：在 `fuxi_next.*` 与 `fuxi.*` 为 ALL，无 root/global 写。本次目标仅 `fuxi_next.*` ALL 足够；不建 `fuxi`，不复制与 next 无关的跨库授权；原 3306 用户与授权不改。
- 沿用现有 `SQLUSER`/`SQLPASSWORD` 作为容器 `MYSQL_USER`/`MYSQL_PASSWORD`；不生成新 app 口令，不修改宿主账号。容器镜像创建的同名账号使用 `@'%'` 以接受宿主网关连接，权限限定 `fuxi_next.*`。
- 仅自动生成容器 `MYSQL_ROOT_PASSWORD`，写入目标机 600 权限 env 文件；不出现在命令行、日志、镜像或 Git。

**备份与导入**

- 备份与恢复验证已完成：本机 25 表逐表精确行数一致、`CHECK TABLE` 全 OK，见 `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z\restore-verification.json`；源元数据快照见 `prep-20261210T093855Z` 下 `schema.sql`/`counts.tsv`/`grants.txt`/`meta.txt`。本设计不重复备份或恢复。
- 首次导入必须使用空目标卷，并确认 next Ctrl 与写库旁挂已停止、备份取自停写窗口。
- 导入前检查 dump 的库名与形态（是否含 `CREATE DATABASE`/`USE`）；确认库名为 `fuxi_next`，不符时停止。
- 若 dump 不含建库语句，先由容器 `MYSQL_DATABASE` 创建 `fuxi_next` 再导入；若含 `CREATE DATABASE`，按 dump 的库名与字符集导入。
- 导入后核对：25 张表、逐表 `COUNT(*)` 对照 `restore-verification.json`/`counts.tsv`（25 行，合计 3510 条记录）、`CHECK TABLE` 全 OK；源 `schema.sql` 与目标 DDL 对照含外键；现有 `SQLUSER` 从宿主可连接并执行一次真实读写。

**切换**

- 保持 next 服务停止；备份 systemd 实际引用的 env 文件。
- 只改数据库连接配置（host/port），保留库名、`SQLUSER`、`SQLPASSWORD`、SSL、端口与证书路径；若使用 `DATABASE_URL`，改为 `mysql+pymysql://<SQLUSER>:<SQLPASSWORD>@127.0.0.1:3307/fuxi_next?charset=utf8mb4`。
- 执行清单只操作 next 单元；DDL/DML 仅对目标 3307 执行；切换前后核对原服务运行状态与源库可用性。源 `fuxi` 仍活跃、可能有合法写入，不要求全库冻结或“checksum 不变”的伪断言。
- 启动 systemd 单元，验证：服务 active、登录/会话可用、真实读写成功、`SHOW PROCESSLIST` 在 3307 上看到应用连接、Node 状态落库且链路 online。
- 验收以 3307 为终态；不要求切回 3306 的演练，也不在已写入 3307 后切回造成丢数据。只有实际失败时才人工恢复 env 并重启，恢复前评估 3307 上的新写入。

**执行顺序（阶段 A）**

1. 预检：3307 空闲、`/var/lib/docker` 约 2.9GB 空间、镜像 digest 已就绪、systemd env 位置、现有账号 `fuxi_app@127.0.0.1` 与 grants。
2. 启动 MySQL 容器（`--env-file` 提供 `MYSQL_ROOT_PASSWORD`、`MYSQL_DATABASE=fuxi_next`、`MYSQL_USER=<SQLUSER>`、`MYSQL_PASSWORD=<SQLPASSWORD>`），等待 healthy；`SHOW VARIABLES` 对照 `manifest.json` 的 `source_settings`。
3. 在空目标卷导入备份；执行 25 表、逐表行数对照 `counts.tsv`、`CHECK TABLE`、DDL/外键对照、现有账号连接与读写核验。
4. 备份并修改 systemd env，启动 next 服务；完成 API、会话、Node 链路核验；核对原服务状态与源库可用性。
5. 记录镜像 tag/digest、容器名、卷名、备份路径、切换时间与核验结果；宿主 3306 与其他库保持可用。

### D3 Ctrl 容器（Phase B，实际部署）

- 镜像基于 Python 3.10 slim，与现网 conda `fuxi-next` 的 Python 3.10 对齐；包目录必须是 `/app/FuxiYu_CtrKernel`，`WORKDIR` 同目录，`CMD ["python", "run.py"]`。
- 单副本；`run.py` 内的 WSS 子进程与 API 同容器、同回环；不挂 Docker socket；`--init` 由容器运行时提供。
- 230 使用 Linux host network，Ctrl 监听 5000；不设固定 bridge IP，不封端口。MySQL 仍在 bridge 内仅绑定 loopback 3307。部署时只停止 next systemd Ctrl 与 next Web PM2，Node 与其他环境保持运行。
- 持久化 `certs/`、`pinned_certs/`、`logs/`；`CTRL_INTERNAL_TOKEN_FILE` 用绝对路径，避免 API 与子进程 CWD 不同导致 token 分裂。
- 镜像排除其内容（`.env`、`*.db`、`certs/*`、`pinned_certs/*`、`logs/*`）；运行期所需空目录可保留。配置由目标机 env 文件注入（`load_dotenv(override=True)` 意味着镜像内不能有 `.env`）。
- 当前 230 next 迁移：把现有 `certs/`、`pinned_certs/` 原样复制到卷；目标副本收紧 0600 且属主为容器运行用户，Ctrl 原身份文件保持 664，Web 原件保持 644/600，DB 迁移阶段不改动原身份文件；比较主机原件→卷内→重启前后 SHA-256，确认 CA/pin 指纹不变；确认 Node 当前 `NODE_CTRL_CA_FILE` 已有 Ctrl CA 公钥且链路可连；SHA 仅作元数据，不输出私钥。
- 全新部署：才允许空卷生成 CA/证书/`internal_token`；不用于 230 当前 next 迁移。
- 健康检查用 TCP 5000（应用在 `create_app` 完成建表/种子后才监听）；日志仍落 `logs/ctrl.log`，挂卷读取。

### D4 Web 容器（Phase B，实际部署）

- 基于 Node 22（与现网 PM2 Node 22.23.4 对齐）；多阶段构建：`npm ci` + `npm run build`，运行阶段 `npm ci --omit=dev`，复制 `dist/` 与 `scripts/`。
- 入口保持 `node scripts/start.mjs`：静态托管 + HTTPS + 同源 `/api` 代理；不引入 nginx，不做通用 SPA 回退（HashRouter）。
- 230 使用 Linux host network，Web 监听 5173；`ENABLE_SSL=true`、`CTRL_IP=127.0.0.1`、`CTRL_PORT=5000`、`CTRL_SCHEME=https`；不设固定 bridge IP。Ctrl 证书 SAN 已含 localhost/127.0.0.1，host network 复用该端点。
- 证书挂载现有 `certs/web.pem`、`certs/web-key.pem`，只读；缺失时先在主机用现有 `gen-cert` 生成，再只读挂载，不在容器内生成。`CTRL_TLS_VERIFY=false`（现有自签 Ctrl 的 SAN 与校验口径不变）、`WEB_IP` 为对外地址。
- Web 镜像排除 `.env`、`*.db`、`certs/*.pem`；不包含私钥或本机数据库。
- 部署时只停止 next Web PM2，启动 Web 容器；Ctrl 端口 5000、Web 端口 5173 保持既有访问面。

### D5 完整 CICD 与秘密边界

- Phase B 实际接线现有 Jenkins：`pandora-jenkins-local` 已由父代理启动并验证管理 API，Fuxi 任务待接线；Dockerfile/Jenkinsfile/deploy 也由该 DSH 负责，本计划不抢写。Jenkins 的 Docker/SSH/凭据/代理能力在接线时核实。
- 完整 CICD：Checkout 双仓 → Ctrl `pytest -m "not integration and not legacy"` → Web `npm ci`/`npm run lint`/`npm test`/`npm run build` → 构建两个镜像并打同一 `RELEASE_TAG` → 部署到 230 next → 真实 HTTP/DB/Node 验证。不增加每次运行的人工审批。
- 镜像 tag 记录两个仓库的 SHA 与构建号；镜像 label 记录 revision，便于回退定位。
- Dockerfile 归属与构建上下文：Ctrl 仓库根 `ctrl/Dockerfile`，Web 仓库根 `web/Dockerfile`；双仓 checkout 到 `ctrl/` 与 `web/`，各自在该目录 `docker build`（上下文为各自仓库根），并传 `--label org.opencontainers.image.revision=<ctrl-sha|web-sha>`；两个镜像都检查 label。
- 镜像 secret 检查用明确排除清单（`.env`、`*.db`、`certs/*`、`pinned_certs/*`、`logs/*`）与文件名存在性检查；`Config.Env` 检查 `MAIL_PASSWORD`/`SQLPASSWORD`/`MYSQL_PASSWORD`/`MYSQL_ROOT_PASSWORD`/`DATABASE_URL` 的 presence，不打印值；不建通用扫描器。
- 构建位置在接线时固定：Jenkins 可用则在 Jenkins 构建，否则在 230 构建或 `docker save | ssh docker load`；CICD 实际使用现有 Jenkins。
- 凭据通过 Jenkins 凭据或目标机 600 env 文件提供；Jenkins SSH 凭据人工导入，可复用现有 230 key；SMTP 授权人工；不新增分发系统。Jenkinsfile 不写秘密，不在 `set -x` 下执行含秘密命令，不把秘密作为 `--build-arg`。
- CA 公钥分发：首次 Node 接入前，运维把 Ctrl CA 公钥文件放到 Node 的 `NODE_CTRL_CA_FILE`；注册 API 只自动下发 uid/pin，不下发 CA；CA 私钥永远留 Ctrl。复制身份材料后目标副本收紧 0600，Ctrl 原文件保持 664，Web 原件保持 644/600，DB 迁移阶段不改动原身份文件。
- 数据库迁移不作为 Jenkins 部署阶段执行；它是 Phase A 的独立、需停写窗口的操作，避免流水线重跑造成二次导入。Jenkins 基建可与 Phase A 并行准备，但容器部署在切库完成后进行。

**配置/秘密清单**

| 类别 | 材料 | 来源/保存位置 | 是否入镜像/Git/日志 |
|---|---|---|---|
| 自动生成 | Ctrl CA、Ctrl 证书/私钥、`internal_token` | 现有 `certs/`，Phase B 原样迁移到持久卷；目标副本 0600 | 否 |
| 自动生成 | Web 自签证书（仅缺失时） | 现有 `certs/web.pem`、`web-key.pem` | 否 |
| 自动生成 | 容器 MySQL root 口令 | 目标机 600 env 文件 | 否 |
| 沿用现有 | `SQLUSER`/`SQLPASSWORD` | 现有 systemd 配置；容器同值 | 否 |
| 人工获取 | SMTP 授权码 | 目标机受限配置或 Jenkins 凭据 | 否 |
| 人工导入 | Jenkins SSH 凭据 | 可复用现有 230 key；不新增分发系统 | 否 |
| 普通配置 | DB host/port/name、`WEB_IP`、端口、`ENABLE_SSL`、`CTRL_SCHEME` | 目标机 env 文件 | 否（非秘密） |
| Node 信任 | 首次 Node 预置 Ctrl CA 公钥到 `NODE_CTRL_CA_FILE`；注册只发 uid/pin；Ctrl 侧 `pinned_certs/` | 运维文件分发；CA 私钥留 Ctrl | 否 |

### D6 验证口径

- **数据库**：25 张表；逐表行数与 `restore-verification.json`/`counts.tsv` 一致；`CHECK TABLE` 通过；源 `schema.sql` 与目标 DDL/外键一致；`SHOW VARIABLES` 对照 `manifest.json` 的 `source_settings`；现有 `SQLUSER` 从宿主连接成功；真实登录/会话/读写成功；Node 状态落库；3307 上有应用连接；3306 与 `fuxi` 库仍可用；不要求源 `fuxi` 全库冻结或 checksum 不变。
- **容器（Phase B）**：Ctrl/Web 使用 230 host network，5000/5173 可达；MySQL 保留 bridge 且仅 127.0.0.1:3307 可达；Ctrl 入口 `python run.py`，Web 入口 `node scripts/start.mjs`；Ctrl 启停无残留 WSS 子进程；当前迁移复制现有 `certs/pinned_certs` 且 CA/pin 指纹不变、Node CA 公钥已预置，全新部署才空卷生成；只停止 next systemd Ctrl 与 next Web PM2，Node 与其他环境保持运行；Web `/` 200、`/api/...` 401、Hash 深链 200、静态 404 语义不变。
- **Jenkins（Phase B）**：完整 CICD 实际接线、双 SHA label、真实部署与验证；不增加每次人工审批。

### D7 230 Node 退役与部署稳定后的主机清理

- 保留规则：迁移验收完成前保留 230 Node；其他机器 Node 始终保留。数据库迁移及真实 Node 链路验收完成后，按用户授权退役 230 Node，连同其承载的用户容器与数据一并清理。
- 230 Node 退役：按 `machine_ip`/`node_uid` 定位 230 机器记录与其业务容器，逐项核对名称/标签；停止 230 Node 服务；只删除该 Node 承载的用户容器与数据，并移除 230 机器记录及信任 pin。MUST NOT 删除新建 `fuxi-next-ctrl`/`fuxi-next-web`/`fuxi-next-mysql`，MUST NOT 影响其他机器 Node 或其容器。
- 退役后核验：Ctrl/Web/API/DB 正常，其他 Node 链路仍在线；失败即停止并报告。
- Phase B Ctrl/Web/MySQL 容器稳定后再做依赖盘点（只读）：systemd 单元的 `ExecStart`/`WorkingDirectory`/`EnvironmentFile`；PM2 进程列表与 `cwd`/`execPath`；`/proc/<pid>/cwd`、`exe`、`cmdline`；`findmnt`/挂载；`conda env list`。记录 230 `wyw` 下被引用的 Miniconda 环境与 Fuxi 仓库路径。
- 候选：未被 systemd、PM2、进程 cwd/执行器、挂载引用的 conda 环境和旧 Fuxi 仓库；先环境、后仓库，分批进行。依赖核实完成前不得删除旧仓库或 Miniconda。
- 保留：仍被服务依赖的环境与目录、certs/配置/备份及其他环境；`fuxi-next` 和 Miniconda 仅在仍有服务依赖时保留，不动其他机器 Node。
- 每批清理后实际核验 Ctrl/Web/API/其他 Node/DB；任一项失败即停止清理并报告。无明确可删项时记录“无可清理项”，不删除。
- 不建清理系统、保险测试或额外分发；本计划不 SSH、不实际清理。

## Risks / Trade-offs

| 风险 | 缓解 |
|---|---|
| `/data` EIO 或根盘空间不足 | 不用 `/data`；命名卷落 `/var/lib/docker`，启动前确认约 2.9GB 空闲足够镜像与数据。 |
| 3307 端口冲突或宿主 3306 被误改 | 预检 `ss`；只发布 `127.0.0.1:3307`；只操作 next 单元；不修改现有 MySQL 配置。 |
| 现有 `fuxi_app@127.0.0.1` 连接容器 | 容器同名账号用 `@'%'` 并限定 `fuxi_next.*`；从宿主实测连接；不改宿主账号与 `fuxi.*` 授权。 |
| 字符集/排序规则/`sql_mode`/`lower_case_table_names` 不一致 | 已确认源变量；`SHOW VARIABLES` 对照 `manifest.json` 的 `source_settings`；按确认值初始化，不额外调参。 |
| 导入/切换期间产生新写入 | 保持 next 服务停止，验证通过后再开放；不要求切回 3306 的演练。 |
| 源 `fuxi` 仍有合法写入 | 不要求全库冻结或 checksum 不变；只核对源库可用性与原服务状态，DDL/DML 仅对 3307。 |
| systemd env 改错 | 改前备份；只改 DB host/port；实际失败时人工恢复并评估 3307 新写入。 |
| host network 端口被占用 | 部署只停止 next systemd Ctrl 与 next Web PM2；确认 5000/5173 释放后再启动，不封端口、不改既有访问面。 |
| 230 Node 退役误删新容器/其他 Node | 按 `machine_ip`/`node_uid` 与业务容器清单核对；显式排除 `fuxi-next-ctrl`/`fuxi-next-web`/`fuxi-next-mysql`；其他机器 Node 不操作；失败即停止。 |
| Jenkins 已 running | Phase B 由另一 DSH 接线；Dockerfile/Jenkinsfile/deploy 不抢写。 |
| CA 公钥未预置到 Node | 首次接入前由运维把 Ctrl CA 公钥放到 `NODE_CTRL_CA_FILE`；注册只发 uid/pin；CA 私钥留 Ctrl。 |
| 身份副本权限过宽 | 复制后目标副本收紧 0600；Ctrl 原件保持 664，Web 原件保持 644/600，DB 迁移阶段不改动原身份文件。 |
| Ctrl 日志只落文件 | 挂载 `logs/` 读取；暂不改 stdout handler。 |
| 两仓版本错配 | 同一 `RELEASE_TAG` + 双 SHA label；只发 `chester-next`。 |
