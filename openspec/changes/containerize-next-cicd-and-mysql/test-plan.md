# Test Plan

<!-- 仅作场景到测试/检查的映射。每个具体定位行有自己的复选框：
     [X] 表示该映射已确认有效（测试/检查存在且断言已核对）；[ ] 表示待定或未确认。
     复选框不代表执行、通过或失败，也不自动等于完整场景覆盖。
     一个场景需要多个测试或只有部分覆盖时，补充行或 Coverage note。 -->

## standard--container-deployment

### Requirement: 服务与静态产物可重复构建

#### Scenario: 按指定版本构建

- Test/check:
  - [ ] `cd ctrl && docker build -f Dockerfile -t fuxi-ctrl:<tag> --label org.opencontainers.image.revision=<ctrl-sha> .`
  - [ ] `cd web && docker build -f Dockerfile -t fuxi-web:<tag> --label org.opencontainers.image.revision=<web-sha> .`
  - [ ] `docker image inspect --format '{{ index .Config.Labels "org.opencontainers.image.revision" }}' fuxi-ctrl:<tag>`
  - [ ] `docker image inspect --format '{{ index .Config.Labels "org.opencontainers.image.revision" }}' fuxi-web:<tag>`
  - [ ] `docker run --rm --entrypoint sh fuxi-ctrl:<tag> -c 'cd /app/FuxiYu_CtrKernel && for p in .env *.db *.sqlite *.sqlite3 certs/*.pem certs/internal_token pinned_certs/*.pem logs/*.log; do test ! -e "$p" || exit 1; done'`
  - [ ] `docker run --rm --entrypoint sh fuxi-web:<tag> -c 'cd /app && for p in .env *.db *.sqlite *.sqlite3 certs/*.pem; do test ! -e "$p" || exit 1; done; test -s dist/index.html; test -s scripts/start.mjs'`
- Assertion scope: 在 `ctrl/` 与 `web/` 两个检出目录分别构建；两个镜像的 revision label 与对应 SHA 一致；Ctrl 镜像不含 `.env`、`*.db`、证书/私钥、`pinned_certs` 证书文件与 `logs` 日志文件；Web 镜像不含 `.env`、本机数据库与 Web 证书/私钥，且含 `dist/` 与 `scripts/start.mjs`。
- Coverage note: 当前没有容器构建测试；以上均为计划项。Dockerfile 分属各仓根，构建上下文为各自仓库根；本检查不建通用扫描器。

### Requirement: 容器保留既有运行职责

#### Scenario: Ctrl 启停及重建

- Test/check:
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_respawns_on_unexpected_exit`
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_does_not_restart_when_stopped`
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_real_subprocess_respawn`
  - [ ] `docker run -d --name fuxi-ctrl ...; docker exec fuxi-ctrl pgrep -af "FuxiYu_CtrKernel.run_node_links"`
  - [ ] `docker stop fuxi-ctrl; pgrep -af "FuxiYu_CtrKernel.run_node_links"`（宿主视角，应无残留子进程）
  - [ ] `docker exec fuxi-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`，在 `docker restart fuxi-ctrl` 前后各执行一次
- Assertion scope: 看护逻辑会在 WSS 子进程意外退出时重启，并使用真实子进程；`test_watch_wss_process_does_not_restart_when_stopped` 只证明未启用（`process_ref[0]=None`）时不 spawn，不声称覆盖主动停止；主动停止由计划中的 `docker stop` 行覆盖；重启前后证书与 pin 字节一致。
- Coverage note: 现有测试只覆盖看护逻辑；容器停止/重启、进程树退出与卷持久化为计划项。

#### Scenario: Web 访问与转发

- Test/check:
  - [X] `scripts/tests/production-entry.integration.mjs::生产入口 loopback 集成：静态、代理、边界与错误`
  - [X] `scripts/tests/production-entry.integration.mjs::上游超时返回 504 且不挂死`
  - [X] `scripts/tests/production-entry.integration.mjs::上游不可达返回 502`
  - [X] `scripts/tests/production-entry.integration.mjs::CTRL_IP 只接受裸 IP，且报错不回显原值`
  - [X] `scripts/tests/production-entry-cli.integration.mjs::正常启动后服务静态与 /api，SIGINT 可退出`
  - [ ] `curl -k https://127.0.0.1:<webport>/` 返回 200；`curl -k https://127.0.0.1:<webport>/api/users/me/permissions` 返回 401；真实 `/assets/*.js` 返回 200；`/apix` 返回非 200 且不转发到 Ctrl；浏览器冒烟访问 `/#/index/containers/1` 能渲染对应路由
- Assertion scope: 现有测试覆盖静态服务、`/api` 精确匹配、401 JSON 与多个 Cookie、静态 404、点号路径拦截、502/504 与 SIGINT 退出；容器 TLS 挂载与 Hash 深链为待执行检查；host network 下 `CTRL_IP=127.0.0.1`，不改 Web 校验。
- Coverage note: `CTRL_IP` 仅接受裸 IP；Phase B 使用 230 host network，Ctrl 监听 5000，Web 以 `127.0.0.1:5000` 访问；非 Hash 的未知路径仍按静态 404 处理。

### Requirement: 230 网络与部署范围

#### Scenario: 网络与访问面保持

- Test/check:
  - [ ] `docker inspect -f '{{.HostConfig.NetworkMode}}' fuxi-ctrl fuxi-web` 为 `host`；230 上 `ss -ltnp` 显示 5000/5173；`curl -k https://127.0.0.1:5000/docs` 返回 200
  - [ ] `mysql --defaults-extra-file=<600-app-cnf> -h127.0.0.1 -P3307 -e "SELECT 1"` 成功；`ss -ltnp | grep 3307` 仅显示 `127.0.0.1:3307`
- Assertion scope: Ctrl/Web 使用 host network 并保持 5000/5173；Web 以 127.0.0.1:5000 访问 Ctrl；MySQL 保留 bridge 且仅 loopback 3307 可达；不设固定 bridge IP、不封端口。
- Coverage note: 待执行；host network 与 MySQL bridge 为 Phase B 实际部署口径。

#### Scenario: 部署停止范围

- Test/check:
  - [ ] 部署前记录 next systemd Ctrl、next Web PM2、Node 与其他环境状态；部署脚本只停止前两项
  - [ ] 部署后 next systemd Ctrl 为 inactive、`pm2 list` 中 next Web 已停；Ctrl/Web 容器运行；Node 与其他环境仍为原运行状态
- Assertion scope: 只停止 next systemd Ctrl 与 next Web PM2；Node 与其他环境保持运行；不替换 Node 或其他环境的运行方式。
- Coverage note: 待执行；停止范围由 deploy 脚本保证，验收时以实际进程/单元状态核对。

### Requirement: Jenkins 执行真实构建发布

#### Scenario: 发布完成

- Test/check:
  - [ ] `Fuxi-Next-CICD` 流水线（完整 CICD：双仓检出→Ctrl 测试→Web 检查/构建→镜像→部署→验证）在 230 next 上实际执行
  - [ ] `docker inspect` 运行中的 Ctrl/Web 容器，确认镜像 label 与两个源码 SHA 一致
  - [ ] 部署后 `curl -k https://<230-next-web>/` 返回 200，`curl -k https://<230-next-web>/api/users/me/permissions` 返回 401
- Assertion scope: 检查、构建、部署与部署后验证均真实执行；验证失败不得记为成功；流水线为完整 CICD，不增加每次人工审批。
- Coverage note: Phase B 实际接线并执行；以上为验收检查。

### Requirement: 230 Node 退役与部署稳定后的主机清理

#### Scenario: 230 Node 退役

- Test/check:
  - [ ] 数据库迁移及真实 Node 链路验收完成后，按 `machines.machine_ip='192.168.5.230'`/`node_uid` 读取该机器记录与业务容器清单，并与 230 上 `docker ps -a` 对照；显式排除 `fuxi-next-ctrl`、`fuxi-next-web`、`fuxi-next-mysql`
  - [ ] 只停用/移除 230 Node 及其业务容器与数据，移除 230 机器记录与信任 pin；其他机器 Node 记录与容器保留
- Assertion scope: 数据库迁移及真实 Node 链路验收完成前保留 230 Node；退役只作用于 230 Node 的业务容器与数据；新建 Ctrl/Web/MySQL 容器未被删除；其他机器 Node 保留；退役后 Ctrl/Web/API/其他 Node/DB 正常。
- Coverage note: 待执行；本计划不 SSH、不实际清理；不得用 `docker rm -f $(docker ps -aq)` 之类全量命令。

#### Scenario: 依赖核实与候选

- Test/check:
  - [ ] Phase B Ctrl/Web/MySQL 容器稳定后，230 Node 退役后，`systemctl cat <next-ctrl-unit>`、`systemctl show <next-ctrl-unit> -p ExecStart,WorkingDirectory,Environment`；`pm2 jlist` 与 `pm2 describe <next-web>`；`ps -o pid,cmd -C python,node`；`readlink /proc/<pid>/cwd`；`findmnt`；`conda env list`
  - [ ] 汇总被 systemd、PM2、进程 cwd/执行器、挂载引用的 Miniconda 环境与 Fuxi 仓库路径；与 `wyw` 下现有环境和旧仓库对照，只列未引用且非保留项；无候选则记录“无可清理项”
- Assertion scope: Phase B Ctrl/Web/MySQL 容器稳定后才执行本组盘点或清理；清点只读 systemd、PM2、进程 cwd/执行器与挂载；候选仅限未引用且非保留项的 Miniconda 环境或旧 Fuxi 仓库；依赖核实完成前不删除旧仓库或 Miniconda；本计划不 SSH、不实际清理。
- Coverage note: Phase B 容器稳定为本组前置；待执行；依赖引用优先于目录名/时间猜测，无明确可删项直接报告无可清理项。

#### Scenario: 分批清理与稳定性

- Test/check:
  - [ ] Phase B Ctrl/Web/MySQL 容器稳定后，先删一批已核实闲置的 Miniconda 环境；删除后核验 `curl -k https://127.0.0.1:5000/docs` 200、`curl -k https://127.0.0.1:5173/` 200、`curl -k https://127.0.0.1:5173/api/users/me/permissions` 401、其他 Node 链路 online、`mysql --defaults-extra-file=<600-app-cnf> -h127.0.0.1 -P3307 -e "SELECT 1"` 成功
  - [ ] 再删一批已核实闲置的旧 Fuxi 仓库；删除后重复同一组 Ctrl/Web/API/其他 Node/DB 核验
  - [ ] 保留项检查：仍被服务依赖的环境与目录、certs/配置/备份及其他环境均存在；`fuxi-next` 和 Miniconda 无服务依赖时可清理
- Assertion scope: Phase B Ctrl/Web/MySQL 容器稳定后才执行本组盘点或清理；只有已核实闲置的环境或旧仓库会被分批删除；每批后 Ctrl/Web/API/其他 Node/DB 实际核验正常；保留仍被服务依赖的环境与目录、certs/配置/备份与其他环境；不建清理系统或保险测试。
- Coverage note: Phase B 容器稳定为本组前置；待执行；任一批次核验失败即停止清理并报告，不继续后续批次。

## standard--database-containerization

### Requirement: 迁移之前备份先落本机

#### Scenario: 完成迁移前置备份

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z\restore-verification.json`（记录本机 MySQL 8.0.46 恢复后 25 表逐表精确行数全一致、`CHECK TABLE` 全 OK；临时 SQL 容器与卷已删除）
  - [ ] `ls -l /home/wyw/fuxi-db-backups/next-20261210T092633Z/fuxi_next.sql.gz`（230 上）；本机 `Get-ChildItem "E:\AI\Fuxi-backups\230-next\next-20261210T092633Z"` 与 `Get-ChildItem "E:\AI\Fuxi-backups\230-next\prep-20261210T093855Z"`
  - [ ] 230 上 `gzip -t fuxi_next.sql.gz && sha256sum fuxi_next.sql.gz`；本机 `Get-FileHash -Algorithm SHA256 "E:\AI\Fuxi-backups\230-next\next-20261210T092633Z\fuxi_next.sql.gz"`；比较两端摘要
  - [ ] 230 上 `zcat fuxi_next.sql.gz | head -n 20`，确认非空并记录是否含 `CREATE DATABASE`/`USE`/GTID 语句；本机核对 `prep-20261210T093855Z` 的 `schema.sql`（25 表）、`counts.tsv`（25 行，合计 3510 条记录）、`grants.txt`、`meta.txt`
- Assertion scope: 备份存在于两端、非空、gzip 完整、两端 SHA-256 一致；源元数据快照含 25 表 `schema.sql`、25 行（合计 3510 条记录）的 `counts.tsv`、`grants.txt` 与 `meta.txt`；恢复验证报告证明 25 表行数全一致且 `CHECK TABLE` 全 OK；切换前不破坏源库。
- Coverage note: 备份与恢复验证已由父代理完成；本计划只核对产物与报告，不重复 `mysqldump`、不重建临时 SQL 容器或卷。

### Requirement: MySQL 数据独立持久化

#### Scenario: 数据库容器重建

- Test/check:
  - [ ] 导入前确认 next Ctrl 与写库旁挂已停止、目标卷为空：`docker volume inspect fuxi-next-mysql-data` 不存在，`docker ps -a --filter name=fuxi-next-mysql` 为空
  - [ ] `docker run -d --name fuxi-next-mysql --env-file <600-env> -p 127.0.0.1:3307:3306 -v fuxi-next-mysql-data:/var/lib/mysql mysql:8.0.46 --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci --lower-case-table-names=0 --sql-mode=<manifest.json source_settings[3]>`
  - [ ] `mysql --defaults-extra-file=<600-root-cnf> -h127.0.0.1 -P3307 -e "SHOW VARIABLES LIKE 'character_set_server'; SHOW VARIABLES LIKE 'collation_server'; SHOW VARIABLES LIKE 'lower_case_table_names'; SHOW VARIABLES LIKE 'sql_mode'"` 对照 `manifest.json` 的 `source_settings[1..4]`
  - [ ] 将 `fuxi_next.sql.gz` 导入空 `fuxi_next`；`mysql --defaults-extra-file=<600-root-cnf> -h127.0.0.1 -P3307 -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='fuxi_next'"` 为 25
  - [ ] 逐表 `COUNT(*)` 对照 `counts.tsv`（合计 3510 行）；`CHECK TABLE` 全 OK；源 `schema.sql` 与目标 `SHOW CREATE TABLE` 对照，覆盖 25 表及外键
  - [ ] `mysql --defaults-extra-file=<600-app-cnf> -h127.0.0.1 -P3307 -e "SELECT 1"` 成功；`SHOW GRANTS` 仅有 USAGE 与 `fuxi_next.*` ALL，无业务全局或 `fuxi.*` 授权；目标 3307 的 `SHOW DATABASES LIKE 'fuxi'` 返回空，原 3306 `fuxi_app@127.0.0.1` 与授权未改
  - [ ] `mysql --defaults-extra-file=<600-source-cnf> -h127.0.0.1 -P3306 -e "SELECT 1"` 源库可用；不比较全库 checksum
  - [ ] 用同一命名卷 `docker stop`/`docker rm`/`docker run` 重建；重复 25 表计数与 `CHECK TABLE`，并重新用应用账号在 3307 执行 `SELECT 1` 和 `SHOW GRANTS`，预期连接成功且授权不变
- Assertion scope: 首次导入在空目标卷、停写窗口内完成；目标 25 表逐表行数与 `counts.tsv`/`restore-verification.json` 一致，`CHECK TABLE` 全 OK，DDL 与外键同源 `schema.sql`；`SHOW VARIABLES` 与 `manifest.json` 的 `source_settings[1..4]` 一致；`fuxi_app@127.0.0.1` 从宿主可连接且仅持有 USAGE 与 `fuxi_next.*` ALL，未创建 `fuxi`、未复制无关跨库授权、原 3306 用户与授权未改；重建后数据与检查结果不变；源 3306 仍可连接。
- Coverage note: 当前没有容器生命周期自动化测试；以上均为计划项。`<600-env>` 含 root 口令与现有 `SQLUSER`/`SQLPASSWORD`，不得打印；不要求源 `fuxi` 全库冻结或 checksum 不变。

### Requirement: 导入核验后切换实际 next 服务

#### Scenario: next 数据库切换

- Test/check:
  - [ ] `cp <systemd-env> <systemd-env>.bak-<timestamp>`，修改前备份
  - [ ] `systemctl restart <next-ctrl-unit> && systemctl is-active <next-ctrl-unit>`
  - [ ] `curl -k https://127.0.0.1:<ctrl-port>/docs` 返回 200；通过迁移保留的有效会话访问 `GET /api/users/me/permissions`，预期 200 和当前权限；由真实 Node 链路触发 `POST /api/internal/runtime/machines`，预期内部请求成功，目标库 `machines.last_seen_at` 在切换时刻之后推进；再次读取确认该写入已落到 3307。不伪造 Node 快照或改动员工资料来制造成功
  - [ ] `mysql --defaults-extra-file=<600-app-cnf> -h127.0.0.1 -P3307 -e "SHOW PROCESSLIST"` 能看到应用连接
  - [ ] 目标 3307 执行 `SELECT COUNT(*) FROM fuxi_next.machines WHERE last_seen_at > <cutover_utc>`，预期至少 1；只读取切换后新增日志确认真实 Node 重连，不能命中旧日志；保留原维护状态，不强制修改维护机器为 ONLINE
  - [ ] 核对其他 fuxi 服务运行状态（若有）与 3306 源库可连接：`mysql --defaults-extra-file=<600-source-cnf> -h127.0.0.1 -P3306 -e "SELECT 1"`；不要求全库冻结或 checksum 不变
- Assertion scope: API 与链路进程都使用 3307；原有数据与会话可读；一次真实写入成功；Node 状态落库且至少一个实际可达 Node 的链路建立，last_seen_at 在切换后推进；执行清单只改 next 单元，DDL/DML 只对 3307；原服务状态与源库可用性已核对；源 `fuxi` 可能有合法写入，不比较 checksum；验收以 3307 为终态。
- Coverage note: 切库为计划项，当前未执行。不要求切回 3306 的演练；只有实际失败时才人工恢复配置，恢复前评估 3307 上的新写入，避免丢数据。

## standard--deployment-credentials

### Requirement: 自动生成的身份材料持久复用

#### Scenario: 首次初始化及后续重建

- Test/check:
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_trusts_machine_pin`
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_keys_pin_by_host`
  - [ ] 当前 230 next 迁移：`docker cp <ctrl-dir>/certs/. fuxi-ctrl:/app/FuxiYu_CtrKernel/certs/` 与 `docker cp <ctrl-dir>/pinned_certs/. fuxi-ctrl:/app/FuxiYu_CtrKernel/pinned_certs/`；比较主机原件、卷内与 `docker restart` 前后 SHA-256，确认 CA/pin 指纹及 internal_token 摘要不变
  - [ ] `sha256sum <ctrl-dir>/certs/*.pem <ctrl-dir>/pinned_certs/*.pem`；`docker exec fuxi-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`（重启前）；`docker restart fuxi-ctrl`；再执行同一容器内摘要并对照；只输出摘要，不输出私钥
  - [ ] `test -s <NODE_CTRL_CA_FILE>` 在 Node 上确认当前 CA 公钥已预置；`docker exec fuxi-ctrl grep "node link established" /app/FuxiYu_CtrKernel/logs/ctrl.log`；机器状态保持 online
  - [ ] `test -s <ctrl-dir>/certs/internal_token`，并比较原件、目标副本和重启后的 SHA-256；目标 `CTRL_INTERNAL_TOKEN_FILE=/app/FuxiYu_CtrKernel/certs/internal_token` 为绝对路径，API 与 WSS 子进程读取同一文件；目标 token 权限为 600，检查不输出内容
  - [ ] 原文件权限 `stat -c '%a %U:%G' <ctrl-dir>/certs/*.pem <ctrl-dir>/pinned_certs/*.pem` 为 664；复制到卷后 `docker exec fuxi-ctrl stat -c '%a %U:%G' ...` 为 600 且属主为容器运行用户，原文件仍为 664
  - [ ] 全新部署场景单列：空 `<certs-volume>` 首次启动生成 `certs/ctrl_ca.pem`、`certs/ctrl_ca-key.pem`、`certs/ctrl.pem`、`certs/ctrl-key.pem`、`certs/internal_token`，第二次启动复用；不用于 230 当前迁移
- Assertion scope: 当前 230 迁移复制既有身份材料，主机原件、卷内与重启前后 SHA-256 一致，CA/pin 指纹不变，Node 当前 `NODE_CTRL_CA_FILE` 已预置 Ctrl CA 公钥且链路可连；目标副本 0600、原文件 664；全新部署才允许空卷生成；SHA 仅作元数据，不输出私钥。
- Coverage note: 现有测试覆盖 pin 信任与 host 定位；当前迁移的复制、指纹核对、权限收紧与重连为待执行检查。空卷生成只适用于全新部署，不作为 230 迁移证据。

### Requirement: 配置与秘密通过部署渠道提供

#### Scenario: 人工材料交付

- Test/check:
  - [ ] `docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' fuxi-ctrl:<tag> | grep -qE "^(MAIL_PASSWORD|SQLPASSWORD|MYSQL_PASSWORD|MYSQL_ROOT_PASSWORD|DATABASE_URL)=" && echo PRESENT || echo ABSENT`，结果应为 `ABSENT`
  - [ ] 对 `fuxi-web:<tag>` 执行同一 `docker image inspect` 存在性检查，结果应为 `ABSENT`
  - [ ] `git grep -lE "(MAIL_PASSWORD|SQLPASSWORD|MYSQL_PASSWORD|MYSQL_ROOT_PASSWORD)=.+|DATABASE_URL=.*@" -- ':!*.example'`，应无文件名输出
  - [ ] `stat -c '%a %U:%G' <env-file>` 为 `600` 且属主为部署账号
  - [ ] Jenkins 控制台日志中 `grep -cE "(MAIL_PASSWORD|SQLPASSWORD|MYSQL_PASSWORD|MYSQL_ROOT_PASSWORD|DATABASE_URL)=.+"` 计数为 0
- Assertion scope: Ctrl 与 Web 镜像的 `Config.Env`、Git 跟踪文件与 Jenkins 日志中不存在完整秘密；证书私钥与 `.env`/数据库文件的排除由 S1 的文件存在性检查覆盖；目标 env 文件仅部署账号可读；检查只输出存在性布尔或计数，不打印秘密值。
- Coverage note: 计划项；使用明确排除清单与键名检查，不建通用扫描器；执行时不得输出任何秘密值。

#### Scenario: Node 信任材料交付

- Test/check:
  - [X] `test/integration/test_machine_enrollment_wss.py::test_register_machine_builds_record_and_pin`
  - [X] `test/integration/test_machine_enrollment_wss.py::test_ctrl_link_dials_node_and_applies_snapshot`
  - [ ] 230 上对 `SELECT machine_ip FROM fuxi_next.machines` 的每台机器执行 `test -s <ctrl-dir>/pinned_certs/<machine_ip>.pem`；另列出多余 pin 文件；`test -s <NODE_CTRL_CA_FILE>`；`grep "node link established" <ctrl-dir>/logs/ctrl.log`
- Assertion scope: 注册写入对端 pin 与机器记录；Ctrl 主动链路携带 uid 拨号并应用快照；每台已注册机器都有 pin 文件，多余 pin 被报告；Node 当前 `NODE_CTRL_CA_FILE` 文件存在；不新增关闭校验的旁路。
- Coverage note: 两个集成测试带 `integration` marker，默认安全套件不运行；运行时 pin 覆盖与链路检查为待执行。现有 TOFU 首连取证与 pin 固定属于既定机制，不是旁路。

### Requirement: 首次接入的 CA 公钥与凭据分发

#### Scenario: 首次 Node 接入

- Test/check:
  - [ ] 注册前在 Node 上 `test -s <NODE_CTRL_CA_FILE>`，确认 Ctrl CA 公钥已由运维预置；`test ! -e <node-dir>/ctrl_ca-key.pem`，确认 CA 私钥不在 Node
  - [ ] 检查注册 API/日志只自动下发 uid/pin，不返回或下发 CA；注册后 `pinned_certs/<machine_ip>.pem` 存在，`machines.node_uid` 与 Node 身份一致
- Assertion scope: 首次 Node 接入前 `NODE_CTRL_CA_FILE` 已有 Ctrl CA 公钥；注册只自动取得 uid/pin；CA 私钥只在 Ctrl，不进入 Node；不新增分发系统。
- Coverage note: 待执行；CA 公钥预置由运维按文件分发，禁止描述为注册 API 自动下发 CA。

#### Scenario: 凭据与副本权限

- Test/check:
  - [ ] 原身份文件 `stat -c '%a' <ctrl-dir>/certs/*.pem` 为 664；复制到目标后 `stat -c '%a'` 为 600，原文件仍为 664
  - [ ] Jenkins 凭据列表含人工导入的 230 SSH key（可复用现有 key）；SMTP 授权人工配置；`git grep` 无秘密；未新增分发系统
- Assertion scope: 目标副本收紧 0600，原身份文件保持 664 且 DB 迁移阶段不改动；SMTP 与 Jenkins SSH 凭据人工提供，Jenkins SSH 可复用 230 key；不新增分发系统。
- Coverage note: 待执行；检查只输出权限位与存在性，不输出密钥内容。
