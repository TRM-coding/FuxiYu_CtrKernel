# standard--deployment-credentials Test Plan

Spec: [spec.md](spec.md)

## Current Mapping

### Requirement: 自动生成的身份材料持久复用

#### Scenario: 首次初始化及后续重建

- Test/check:
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_trusts_machine_pin`
  - [X] `test/machine/test_node_link.py::test_build_link_ssl_context_keys_pin_by_host`
  - [X] `deploy/deploy-next.sh::prepare_runtime_material`（`install -m 600` 复制 `ctrl.pem`/`ctrl-key.pem`/`ctrl_ca.pem`/`ctrl_ca-key.pem`、`internal_token`、`pinned_certs/*.pem`、Web `web.pem`/`web-key.pem`；`cmp` 源与运行时副本；源 `/home/wyw/FuxiYu_Next/FuxiYu_CtrKernel/certs` 保持 664）
  - [X] `docker exec fuxi-next-ctrl sha256sum /app/FuxiYu_CtrKernel/certs/*.pem /app/FuxiYu_CtrKernel/pinned_certs/*.pem`，在 `docker restart fuxi-next-ctrl` 前后对照
  - [ ] `test -s` Node 10.126.59.25 的 `NODE_CTRL_CA_FILE`；`docker exec fuxi-next-ctrl grep "node link established" /app/FuxiYu_CtrKernel/logs/ctrl.log`
  - [X] `test -s /home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs/internal_token`；比较源/运行时/重启后 SHA-256；`CTRL_INTERNAL_TOKEN_FILE=/app/FuxiYu_CtrKernel/certs/internal_token`，权限 600
  - [X] 原身份文件 `stat -c '%a %U:%G'` 为 664；运行时 `/home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs` 副本为 600 且属主为容器运行用户
  - [X] `utils/cert_utils.py::ensure_ctrl_certificates` + `services/container_module/node_comms_modules/runtime_push.py::_read_internal_token`：两个临时容器进程使用同一空证书挂载目录，首次核对五个文件非空，第二次比较各文件 SHA-256 相同；不调用 `create_app`，不接触当前迁移身份或数据库
- Assertion scope: 两个 pin 测试断言按机器 pin 作为信任锚、按裸 host 定位；`prepare_runtime_material` 断言首次 seed 使用 `install -m 600`、`cmp` 源与运行时副本、源文件保持 664、已有运行时副本复用；其余手工检查断言容器重启前后摘要、internal_token 路径/权限、Node CA 文件与空卷生成。
- Coverage note: 缺少容器重启前后身份摘要、运行时权限与空卷首次生成的检查。

### Requirement: 配置与秘密通过部署渠道提供

#### Scenario: 人工材料交付

- Test/check:
  - [X] `deploy/deploy-next.sh::assert_image_env_clean`（两镜像 `Config.Env` 无 `MAIL_PASSWORD`/`SQLPASSWORD`/`MYSQL_PASSWORD`/`MYSQL_ROOT_PASSWORD`/`DATABASE_URL`/`SECRET_KEY`）
  - [X] `deploy/deploy-next.sh::prepare_ctrl_env`/`prepare_web_env`（`/home/wyw/FuxiYu_Next/cicd/env/ctrl.env`、`web.env` 权限 600）
  - [X] `deploy/deploy-next.sh::assert_ctrl_image_files`/`assert_web_image_files`（镜像内 `.env`/数据库/证书/私钥）
  - [X] `Jenkinsfile::打包源码并检查秘密`（双仓源码归档）
  - [X] Jenkins 凭据 `fuxi-230-deploy-key` 人工导入（可复用 230 key）；SMTP 授权人工配置；无新增分发系统
- Assertion scope: `assert_image_env_clean` 断言两镜像 Config.Env 无秘密键；`prepare_ctrl_env`/`prepare_web_env` 断言目标 env 权限为 600；两个镜像文件检查断言 `.env`/数据库/证书/私钥不存在；Jenkins stage 断言源码归档无秘密；手工项断言 Jenkins SSH 凭据与 SMTP 人工配置存在且不新增分发系统。
- Coverage note: 缺少 Jenkins 凭据 `fuxi-230-deploy-key` 与 SMTP 人工材料的存在性检查。

#### Scenario: Node 信任材料交付

- Test/check:
  - [X] `test/integration/test_machine_enrollment_wss.py::test_register_machine_builds_record_and_pin`
  - [X] `test/integration/test_machine_enrollment_wss.py::test_ctrl_link_dials_node_and_applies_snapshot`
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`node_data_removed.pinned_cert_retained`（`10.126.59.25.pem` 保留）、`verification.machine_7` online、CA 文件保留
  - [X] `docker exec fuxi-next-ctrl grep "node link established" /app/FuxiYu_CtrKernel/logs/ctrl.log`
- Assertion scope: 集成测试断言注册写 pin/机器记录、Ctrl 主动链路带 uid 拨号并应用快照；退役报告断言 machine 7 pin/CA 保留且在线；手工项断言容器 Ctrl 与剩余 Node 的链路日志。
- Coverage note: 缺少容器 Ctrl 与剩余 Node 10.126.59.25 的实际链路检查。

### Requirement: 首次接入的 CA 公钥与凭据分发

#### Scenario: 首次 Node 接入

- Test/check:
  - [X] `test/integration/test_machine_enrollment_wss.py::test_register_machine_builds_record_and_pin`（仅 uid/pin 与建档，不含 CA 预置）
  - [ ] Node 10.126.59.25 的 `NODE_CTRL_CA_FILE` 已预置 Ctrl CA 公钥；`test ! -e` 该 Node 上的 `ctrl_ca-key.pem`
  - [X] 注册 API/日志只自动下发 uid/pin，不返回或下发 CA；注册后 `pinned_certs/10.126.59.25.pem` 与 `machines.node_uid` 一致
- Assertion scope: 集成测试断言注册写出机器记录与 pin、uid 生效；手工项断言 Node 的 CA 公钥文件已预置、CA 私钥不在 Node、注册 API/日志不返回 CA、pin 与 uid 一致。
- Coverage note: 缺少 CA 公钥预置与“注册不下发 CA”的检查。

#### Scenario: 凭据与副本权限

- Test/check:
  - [X] `deploy/deploy-next.sh::prepare_runtime_material`：源 `certs/*.pem` 保持 664；运行时 `/home/wyw/FuxiYu_Next/cicd/runtime/ctrl/certs` 与 `/runtime/web/certs` 副本为 600、属主为容器运行用户；`cmp` 源/副本一致
  - [X] Jenkins 凭据 `fuxi-230-deploy-key` 已人工导入（可复用现有 230 key）；SMTP 人工配置；未新增分发系统
- Assertion scope: `prepare_runtime_material` 断言源 `certs/*.pem` 保持 664、运行时副本 600/属主为容器运行用户、`cmp` 源与副本一致；手工项断言 Jenkins SSH 凭据与 SMTP 人工配置存在。
- Coverage note: 缺少 Jenkins 凭据/SMTP 人工材料检查。
