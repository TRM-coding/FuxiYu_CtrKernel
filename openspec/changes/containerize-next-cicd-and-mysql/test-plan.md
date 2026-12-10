# Test Plan

<!-- 仅作场景到测试/检查的映射。每个具体定位行有自己的复选框：
     [X] 表示该映射已确认有效（测试/检查存在且断言已核对）；[ ] 表示待定或未确认。
     复选框不代表执行、通过或失败，也不自动等于完整场景覆盖。
     一个场景需要多个测试或只有部分覆盖时，补充行或 Coverage note。 -->

## standard--container-deployment

### Requirement: 服务与静态产物可重复构建

#### Scenario: 按指定版本构建

- Test/check:
  - [X] `deploy/deploy-next.sh::build_image`（Ctrl/Web 两镜像；`org.opencontainers.image.revision` 对应两个 SHA，`title`/`version` label）
  - [X] `deploy/deploy-next.sh::assert_image_env_clean`（两镜像 `Config.Env` 不含秘密键）
  - [X] `deploy/deploy-next.sh::assert_ctrl_image_files`（`.env`/`.env.local`、`*.db/*.sqlite*`、`certs/*.pem|*.key`、`internal_token`、`pinned_certs/*.pem`、`logs/*.log`）
  - [X] `deploy/deploy-next.sh::assert_web_image_files`（`.env`、`*.db/*.sqlite*`、`certs/*.pem|*.key`、`dist/index.html`、`scripts/start.mjs`、`scripts/start-config.mjs`）
  - [X] `Jenkinsfile::打包源码并检查秘密`（双仓源码归档中的 `.env`、证书/私钥、数据库文件）
- Assertion scope: `build_image` 从两个检出目录构建并写 revision/title/version label；`assert_image_env_clean` 断言两镜像 Config.Env 无秘密键；`assert_ctrl_image_files` 断言 `.env`/`.env.local`、数据库、证书/私钥、internal_token、pinned_certs、logs 不存在；`assert_web_image_files` 断言 `.env`、数据库、证书/私钥不存在且 `dist/index.html`/`scripts/start.mjs`/`scripts/start-config.mjs` 存在；Jenkins stage 断言源码归档不含上述秘密文件。

### Requirement: 容器保留既有运行职责

#### Scenario: Ctrl 启停及重建

- Test/check:
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_respawns_on_unexpected_exit`
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_does_not_restart_when_stopped`
  - [X] `test/test_wss_supervisor.py::test_watch_wss_process_real_subprocess_respawn`
  - [X] `deploy/deploy-next.sh::docker run --init --network host --name fuxi-next-ctrl` + WSS 子进程检查（`FuxiYu_CtrKernel.run_node_links`）
  - [ ] `docker stop fuxi-next-ctrl` 后宿主 `pgrep -af "FuxiYu_CtrKernel.run_node_links"` 无残留
  - [ ] `docker exec fuxi-next-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`，在 `docker restart fuxi-next-ctrl` 前后对照
- Assertion scope: WSS 测试断言看护线程在意外退出时重启、未启用（`process_ref[0]=None`）时不 spawn、真实子进程可重启；deploy 脚本断言 `fuxi-next-ctrl` 启动后存在 `FuxiYu_CtrKernel.run_node_links` 子进程。
- Coverage note: 缺少 Ctrl 容器主动停止、重启及卷持久化的检查。

#### Scenario: Web 访问与转发

- Test/check:
  - [X] `scripts/tests/production-entry.integration.mjs::生产入口 loopback 集成：静态、代理、边界与错误`
  - [X] `scripts/tests/production-entry.integration.mjs::isApiPath 只认 /api 与 /api/ 族`
  - [X] `scripts/tests/production-entry.integration.mjs::hasDotSegment 拦住点号与编码点号路径`
  - [X] `scripts/tests/production-entry.integration.mjs::上游超时返回 504 且不挂死`
  - [X] `scripts/tests/production-entry.integration.mjs::上游不可达返回 502`
  - [X] `scripts/tests/production-entry.integration.mjs::CTRL_IP 只接受裸 IP，且报错不回显原值`
  - [X] `scripts/tests/production-entry-cli.integration.mjs::正常启动后服务静态与 /api，SIGINT 可退出`
  - [X] `deploy/deploy-next.sh::wait_http` 与 HTTP/静态资源检查（Web 5173 首页 200、API 401、`/apix` 非 200、首页 `/assets/*.js` 可取）
  - [ ] 浏览器真实访问 `https://192.168.5.230:5173/#/index/containers/<id>` 并渲染对应路由
- Assertion scope: Web 测试断言静态服务、`/api` 精确匹配、401 JSON/多 Cookie、静态 404、点号路径拦截、502/504、SIGINT 退出；deploy 脚本断言 Web 首页、API 401、`/apix` 边界与构建资源可取。
- Coverage note: 缺少浏览器 Hash 深链真实渲染检查。

### Requirement: 230 网络与部署范围

#### Scenario: 网络与访问面保持

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target.bind`=`127.0.0.1:3307`、`target.fuxi_db_absent`、`preserved.source_3306_available`
  - [X] `deploy/deploy-next.sh::docker run --network host --name fuxi-next-ctrl` / `--name fuxi-next-web` + `wait_http` 检查 5000/5173
- Assertion scope: 迁移报告字段断言 MySQL 仅绑定 `127.0.0.1:3307`、目标未建 `fuxi` 库、源 3306 可用；deploy 脚本以 `--network host` 启动 Ctrl/Web，并用 `wait_http` 断言 Ctrl 5000 `/docs` 与 Web 5173 首页可达。

#### Scenario: 部署停止范围

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\ctrl-stop-check.json`::`old_ctrl_state=inactive`、`old_wss_process_count=0`、`port5000_listening=false`
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`not_touched.source_mysql_3306`、`not_touched.data_mount`、`not_touched.other_machines`、`verification.machine_7`
  - [X] `deploy/deploy-next.sh::pm2_lookup`（`name=FuxiYu` + `pm_cwd`，按 `pm_id` 停止）与 `docker run` 启动 `fuxi-next-ctrl`/`fuxi-next-web`
  - [ ] 部署后 `docker inspect -f '{{.State.Running}}' fuxi-next-ctrl fuxi-next-web` 为 true；`pm2 list` 中 next Web 已停；其他 Node 10.126.59.25 保持 online
- Assertion scope: `ctrl-stop-check` 断言旧 Ctrl inactive、旧 WSS 计数 0、5000 未监听；退役报告断言源 3306、数据挂载、其他机器未动且 machine 7 保留；deploy 脚本按 `name+cwd` 精确定位 PM2 并按 `pm_id` 停止，再启动 Ctrl/Web 容器。
- Coverage note: 缺少部署后 PM2/其他 Node 运行态检查。

### Requirement: Jenkins 执行真实构建发布

#### Scenario: 发布完成

- Test/check:
  - [X] `Jenkinsfile::Ctrl 安全检查 (Python 3.10)`（pytest 安全套件、coverage、junit）
  - [X] `Jenkinsfile::Web 检查与多版本测试`（Node 20.19.0/22.23.3/26.8.1；`npm ci`、`npm test`、`npm run build`、`npm run lint`）
  - [X] `Jenkinsfile::打包源码并检查秘密`
  - [X] `Jenkinsfile::部署到 230 next` → `deploy/deploy-next.sh`
  - [X] `Jenkinsfile::部署后真实复核`（Web 200、API 401、运行容器 revision label）
- Assertion scope: Ctrl stage 断言 Python 3.10 下安全套件与报告产物；Web stage 断言三个 Node 版本的安装/测试/构建与 lint；打包 stage 断言源码归档无秘密；部署 stage 调用 deploy-next.sh；复核 stage 断言 Web 200、API 401、两个运行容器 revision label 与 SHA 一致。

### Requirement: 230 Node 退役与部署稳定后的主机清理

#### Scenario: 230 Node 退役

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`cutover.node_links`（含 230 与 10.126.59.25）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`api_removal`（machine 1 通过 `POST /api/machines/remove_machine` 移除，剩余 machine 7）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`node_stop`（`active=false`、`enabled=false`、5789 未监听、进程不存在）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`database_cleanup` 与 `node_data_removed`（machine 1 行清零；`container=testingcontainer`、`bind_directories` 清理、`fuxi_image_tags_removed`、pin 移除、CA 保留、父目录保留；其他 machine 行保留）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`verification`（Ctrl `/docs` 200、Web 200、未认证 API 401、3307 `SELECT 1`、`machines_only_7`、machine 7 online/last_seen 推进）
  - [ ] 部署后确认新建 `fuxi-next-ctrl`/`fuxi-next-web` 未被退役/清理删除，`fuxi-next-mysql`、`fuxi-next-mysql-data` 与 `network-portal-*` 保留
- Assertion scope: `cutover.node_links` 断言迁移验收阶段 230 与 machine 7 链路均建立；`api_removal` 断言 machine 1 被移除、仅剩 machine 7；`node_stop` 断言 Node 服务 inactive/disabled、5789 不监听、进程不存在；`database_cleanup`/`node_data_removed` 断言 machine 1 行与业务容器/数据清理、pin 移除、CA/父目录及其他 machine 行保留；`verification` 断言退役后 Ctrl/Web/API/DB 与 machine 7 在线。
- Coverage note: 缺少退役后新建 Ctrl/Web 容器与退役脚本的共存检查。

#### Scenario: 依赖核实与候选

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`not_touched.old_repos_and_miniconda=true`
  - [ ] `systemctl show fuxiyu_ctrlkernel.service -p ExecStart,WorkingDirectory,Environment`；`pm2 describe FuxiYu`；`ps -o pid,cmd -C python,node`；`readlink /proc/<pid>/cwd`；`findmnt`；`conda env list`
  - [ ] 汇总 systemd、PM2、进程 cwd/执行器、挂载引用的 Miniconda 环境与 Fuxi 仓库路径；无候选则记录“无可清理项”
- Assertion scope: `not_touched.old_repos_and_miniconda` 断言旧仓库/MinIConda 未被清理；命令清点 systemd、PM2、进程 cwd/执行器、挂载与 conda 环境，并断言候选仅来自未被引用的非保留项。
- Coverage note: 缺少实际依赖清单与候选判定检查。

#### Scenario: 分批清理与稳定性

- Test/check:
  - [ ] 删除一批已核实闲置的 Miniconda 环境后，核验 `deploy/deploy-next.sh` 的 Ctrl 5000/Web 5173/API 401/镜像 label 检查，及 `mysql ... -P3307 -e "SELECT 1"`、剩余 Node 10.126.59.25 online
  - [ ] 删除一批已核实闲置的旧 Fuxi 仓库后，重复同一组 Ctrl/Web/API/其他 Node/DB 核验
  - [ ] 保留项检查：仍被服务依赖的环境与目录、`certs`、配置、备份、其他环境；`fuxi-next`/Miniconda 仅在仍有依赖时保留
- Assertion scope: 每批删除后断言 Ctrl 5000/Web 5173/API 401/镜像 label、3307 DB 与剩余 Node 10.126.59.25 online 仍正常；保留项断言依赖中的环境/目录、`certs`、配置、备份及其他环境未被删除。
- Coverage note: 缺少实际分批清理与逐批稳定性检查。

## standard--database-containerization

### Requirement: 迁移之前备份先落本机

#### Scenario: 完成迁移前置备份

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z\restore-verification.json`::`status=restored_and_verified`、25 表逐表计数、`check_table` 全 OK
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`backup`（`remote_gzip`、`local_dir`、`sha256`、`restore_verification`、`restore_status`、`backup_recreated=false`）
- Assertion scope: `restore-verification.json` 断言恢复状态、25 表逐表计数与 `check_table` 全 OK；`migration-result.json::backup` 断言源/本机路径、SHA-256、恢复验证引用、`restore_status` 与非重建标记。

### Requirement: MySQL 数据独立持久化

#### Scenario: 数据库容器重建

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target`（`container=fuxi-next-mysql`、`volume=fuxi-next-mysql-data`、`bind=127.0.0.1:3307`、`server_version=8.0.46`、`tables=25`、`ddl.identical_to_source=true`、`check_table=all_25_ok`）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target.rebuild_same_volume`（`done=true`、`table_count=25`、`counts_match=true`、`check_all_ok=true`、`app_connection=true`、`grants_preserved=true`）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target.app_grants`（仅 USAGE + `fuxi_next.*`）、`fuxi_db_absent=true`、`target.app_mysql_select_1=true`、`target.app_pymysql_select_1=true`
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`preserved`（`source_3306_available`、`source_fuxi_db_present`、`source_grants_unchanged`）
- Assertion scope: `target` 断言容器/命名卷/loopback 绑定/版本/25 表/DDL 与源一致/CHECK 全 OK；`rebuild_same_volume` 断言同卷重建后表数、计数、CHECK、应用连接与授权保持；`app_grants` 断言仅 USAGE + `fuxi_next.*`，`fuxi` 不存在，MySQL 与 pymysql 的 `SELECT 1` 成功；`preserved` 断言源 3306、`fuxi`、源授权保留。

### Requirement: 导入核验后切换实际 next 服务

#### Scenario: next 数据库切换

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`cutover`（`changed_keys` 仅 SQLPORT 3306→3307、`service_active`、`docs_status=200`、`session_permissions_status=200`、`target_processlist_app_connections`、`node_links`、`last_seen_current`）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`verification`（`machines_only_7`、machine 7 online/last_seen advanced；退役后 Ctrl 200/Web 200/API 401/3307 可用）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`preserved`（`source_3306_available`、`source_fuxi_db_present`、`source_grants_unchanged`）
- Assertion scope: `cutover` 断言仅 SQLPORT 变为 3307、服务 active、`/docs` 200、保留会话权限 200、3307 有应用连接、Node 链路建立、last_seen 更新；退役报告断言 machine 7 在线/last_seen 推进、Ctrl/Web/API/3307 正常；`preserved` 断言源 3306、`fuxi`、源授权保留。

## standard--deployment-credentials

### Requirement: 自动生成的身份材料持久复用

#### Scenario: 首次初始化及后续重建

- Test/check:
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_trusts_machine_pin`
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_keys_pin_by_host`
  - [X] `deploy/deploy-next.sh::prepare_runtime_material`（`install -m 600` 复制 `ctrl.pem`/`ctrl-key.pem`/`ctrl_ca.pem`/`ctrl_ca-key.pem`、`internal_token`、`pinned_certs/*.pem`、Web `web.pem`/`web-key.pem`；`cmp` 源与运行时副本；源 `/home/wyw/FuxiYu_Next/FuxiYu_CtrKernel/certs` 保持 664）
  - [ ] `docker exec fuxi-next-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`，在 `docker restart fuxi-next-ctrl` 前后对照
  - [ ] `test -s` Node 10.126.59.25 的 `NODE_CTRL_CA_FILE`；`docker exec fuxi-next-ctrl grep "node link established" /app/FuxiYu_CtrKernel/logs/ctrl.log`
  - [ ] `test -s /home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs/internal_token`；比较源/运行时/重启后 SHA-256；`CTRL_INTERNAL_TOKEN_FILE=/app/FuxiYu_CtrKernel/certs/internal_token`，权限 600
  - [ ] 原身份文件 `stat -c '%a %U:%G'` 为 664；运行时 `/home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs` 副本为 600 且属主为容器运行用户
  - [ ] `utils/cert_utils.py::ensure_ctrl_certificates` + `services/container_module/node_comms_modules/runtime_push.py::_read_internal_token`：两个临时容器进程使用同一空证书挂载目录，首次核对五个文件非空，第二次比较各文件 SHA-256 相同；不调用 `create_app`，不接触当前迁移身份或数据库
- Assertion scope: 两个 pin 测试断言按机器 pin 作为信任锚、按裸 host 定位；`prepare_runtime_material` 断言首次 seed 使用 `install -m 600`、`cmp` 源与运行时副本、源文件保持 664、已有运行时副本复用；其余手工检查断言容器重启前后摘要、internal_token 路径/权限、Node CA 文件与空卷生成。
- Coverage note: 缺少容器重启前后身份摘要、运行时权限与空卷首次生成的检查。

### Requirement: 配置与秘密通过部署渠道提供

#### Scenario: 人工材料交付

- Test/check:
  - [X] `deploy/deploy-next.sh::assert_image_env_clean`（两镜像 `Config.Env` 无 `MAIL_PASSWORD`/`SQLPASSWORD`/`MYSQL_PASSWORD`/`MYSQL_ROOT_PASSWORD`/`DATABASE_URL`/`SECRET_KEY`）
  - [X] `deploy/deploy-next.sh::prepare_ctrl_env`/`prepare_web_env`（`/home/wyw/FuxiYu_Next/cicd/env/ctrl.env`、`web.env` 权限 600）
  - [X] `deploy/deploy-next.sh::assert_ctrl_image_files`/`assert_web_image_files`（镜像内 `.env`/数据库/证书/私钥）
  - [X] `Jenkinsfile::打包源码并检查秘密`（双仓源码归档）
  - [ ] Jenkins 凭据 `fuxi-230-deploy-key` 人工导入（可复用 230 key）；SMTP 授权人工配置；无新增分发系统
- Assertion scope: `assert_image_env_clean` 断言两镜像 Config.Env 无秘密键；`prepare_ctrl_env`/`prepare_web_env` 断言目标 env 权限为 600；两个镜像文件检查断言 `.env`/数据库/证书/私钥不存在；Jenkins stage 断言源码归档无秘密；手工项断言 Jenkins SSH 凭据与 SMTP 人工配置存在且不新增分发系统。
- Coverage note: 缺少 Jenkins 凭据 `fuxi-230-deploy-key` 与 SMTP 人工材料的存在性检查。

#### Scenario: Node 信任材料交付

- Test/check:
  - [X] `test/integration/test_machine_enrollment_wss.py::test_register_machine_builds_record_and_pin`
  - [X] `test/integration/test_machine_enrollment_wss.py::test_ctrl_link_dials_node_and_applies_snapshot`
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`node_data_removed.pinned_cert_retained`（`10.126.59.25.pem` 保留）、`verification.machine_7` online、CA 文件保留
  - [ ] `docker exec fuxi-next-ctrl grep "node link established" /app/FuxiYu_CtrKernel/logs/ctrl.log`
- Assertion scope: 集成测试断言注册写 pin/机器记录、Ctrl 主动链路带 uid 拨号并应用快照；退役报告断言 machine 7 pin/CA 保留且在线；手工项断言容器 Ctrl 与剩余 Node 的链路日志。
- Coverage note: 缺少容器 Ctrl 与剩余 Node 10.126.59.25 的实际链路检查。

### Requirement: 首次接入的 CA 公钥与凭据分发

#### Scenario: 首次 Node 接入

- Test/check:
  - [X] `test/integration/test_machine_enrollment_wss.py::test_register_machine_builds_record_and_pin`（仅 uid/pin 与建档，不含 CA 预置）
  - [ ] Node 10.126.59.25 的 `NODE_CTRL_CA_FILE` 已预置 Ctrl CA 公钥；`test ! -e` 该 Node 上的 `ctrl_ca-key.pem`
  - [ ] 注册 API/日志只自动下发 uid/pin，不返回或下发 CA；注册后 `pinned_certs/10.126.59.25.pem` 与 `machines.node_uid` 一致
- Assertion scope: 集成测试断言注册写出机器记录与 pin、uid 生效；手工项断言 Node 的 CA 公钥文件已预置、CA 私钥不在 Node、注册 API/日志不返回 CA、pin 与 uid 一致。
- Coverage note: 缺少 CA 公钥预置与“注册不下发 CA”的检查。

#### Scenario: 凭据与副本权限

- Test/check:
  - [X] `deploy/deploy-next.sh::prepare_runtime_material`：源 `certs/*.pem` 保持 664；运行时 `/home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs` 与 `/runtime/web/certs` 副本为 600、属主为容器运行用户；`cmp` 源/副本一致
  - [ ] Jenkins 凭据 `fuxi-230-deploy-key` 已人工导入（可复用现有 230 key）；SMTP 人工配置；未新增分发系统
- Assertion scope: `prepare_runtime_material` 断言源 `certs/*.pem` 保持 664、运行时副本 600/属主为容器运行用户、`cmp` 源与副本一致；手工项断言 Jenkins SSH 凭据与 SMTP 人工配置存在。
- Coverage note: 缺少 Jenkins 凭据/SMTP 人工材料检查。
