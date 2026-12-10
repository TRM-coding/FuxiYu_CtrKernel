# standard--container-deployment Test Plan

Spec: [spec.md](spec.md)

## Current Mapping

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
  - [X] `docker stop fuxi-next-ctrl` 后宿主 `pgrep -af "FuxiYu_CtrKernel.run_node_links"` 无残留
  - [X] `docker exec fuxi-next-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`，在 `docker restart fuxi-next-ctrl` 前后对照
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
  - [X] 浏览器真实访问 `https://192.168.5.230:5173/#/index/containers/<id>` 并渲染对应路由
- Assertion scope: Web 测试断言静态服务、`/api` 精确匹配、401 JSON/多 Cookie、静态 404、点号路径拦截、502/504、SIGINT 退出；deploy 脚本断言 Web 首页、API 401、`/apix` 边界与构建资源可取。
- Coverage note: 浏览器 Hash 深链由上述真实访问检查覆盖。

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
  - [X] 部署后 `docker inspect -f '{{.State.Running}}' fuxi-next-ctrl fuxi-next-web` 为 true；`pm2 list` 中 next Web 已停；其他 Node 10.126.59.25 保持 online
- Assertion scope: `ctrl-stop-check` 断言旧 Ctrl inactive、旧 WSS 计数 0、5000 未监听；退役报告断言源 3306、数据挂载、其他机器未动且 machine 7 保留；deploy 脚本按 `name+cwd` 精确定位 PM2 并按 `pm_id` 停止，再启动 Ctrl/Web 容器。
- Coverage note: 部署后容器/PM2/Node 运行态由上述检查覆盖。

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
  - [X] 部署后确认新建 `fuxi-next-ctrl`/`fuxi-next-web` 未被退役/清理删除，`fuxi-next-mysql`、`fuxi-next-mysql-data` 与 `network-portal-*` 保留
- Assertion scope: `cutover.node_links` 断言迁移验收阶段 230 与 machine 7 链路均建立；`api_removal` 断言 machine 1 被移除、仅剩 machine 7；`node_stop` 断言 Node 服务 inactive/disabled、5789 不监听、进程不存在；`database_cleanup`/`node_data_removed` 断言 machine 1 行与业务容器/数据清理、pin 移除、CA/父目录及其他 machine 行保留；`verification` 断言退役后 Ctrl/Web/API/DB 与 machine 7 在线。
- Coverage note: 退役后容器共存由上述检查覆盖。

#### Scenario: 依赖核实与候选

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`not_touched.old_repos_and_miniconda=true`
  - [X] `systemctl show fuxiyu_ctrlkernel.service -p ExecStart,WorkingDirectory,Environment`；`pm2 describe FuxiYu`；`ps -o pid,cmd -C python,node`；`readlink /proc/<pid>/cwd`；`findmnt`；`conda env list`
  - [X] 汇总 systemd、PM2、进程 cwd/执行器、挂载引用的 Miniconda 环境与 Fuxi 仓库路径；无候选则记录“无可清理项”
- Assertion scope: `not_touched.old_repos_and_miniconda` 断言旧仓库/MinIConda 未被清理；命令清点 systemd、PM2、进程 cwd/执行器、挂载与 conda 环境，并断言候选仅来自未被引用的非保留项。
- Coverage note: 缺少实际依赖清单与候选判定检查。

#### Scenario: 分批清理与稳定性

- Test/check:
  - [X] 删除一批已核实闲置的 Miniconda 环境后，核验 `deploy/deploy-next.sh` 的 Ctrl 5000/Web 5173/API 401/镜像 label 检查，及 `mysql ... -P3307 -e "SELECT 1"`、剩余 Node 10.126.59.25 online
  - [X] 删除一批已核实闲置的旧 Fuxi 仓库后，重复同一组 Ctrl/Web/API/其他 Node/DB 核验
  - [X] 保留项检查：仍被服务依赖的环境与目录、`certs`、配置、备份、其他环境；`fuxi-next`/Miniconda 仅在仍有依赖时保留
- Assertion scope: 每批删除后断言 Ctrl 5000/Web 5173/API 401/镜像 label、3307 DB 与剩余 Node 10.126.59.25 online 仍正常；保留项断言依赖中的环境/目录、`certs`、配置、备份及其他环境未被删除。
- Coverage note: 缺少实际分批清理与逐批稳定性检查。
