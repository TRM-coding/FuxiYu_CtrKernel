# Proposal

## Why

Ctrl、Web 及 next 数据库需要从依赖主机工作目录的运行方式，转为可重复构建、可交付容器的部署方式，并交由 Jenkins 执行真实 CI/CD。复用 Pandora 的流水线经验，同时明确 Fuxi 特有的 Node 链路、证书信任和配置持久化边界。

## What Changes

- 按阶段实际完成 Ctrl 服务镜像与 Web 运行镜像（静态产物 + 同源 API 代理）、运行依赖、网络及持久化配置；Ctrl 保留现有 Node 链路看护和调度语义，其他机器 Node 保持原运行不容器化；230 Node 在迁移验收后按用户授权退役。Ctrl/Web 在 230 使用宿主网络，端口保持 5000/5173；最终入口为 Ctrl `python run.py`、Web `node scripts/start.mjs`。
- 复用现有 Pandora Jenkins 新增 Fuxi 独立任务，仅发 Ctrl/Web `chester-next` 并只更新 230 的 next 环境；完整 CICD 实际构建、部署并验证，记录两个源码版本与对应镜像。部署只停止 next systemd Ctrl 与 next Web PM2，其他环境与 Node 保留。
- 按配置及密钥类别明确自动生成、首次初始化、持久化、人工获取和 Node 分发路径。首次 Node 的 `NODE_CTRL_CA_FILE` 必须预置 Ctrl CA 公钥文件；注册 API 只自动下发 uid/pin，不下发 CA；CA 私钥永远留 Ctrl；SMTP 授权人工、Jenkins SSH 凭据人工导入并可复用现有 230 key；不新增分发系统。复制材料后目标副本收紧 0600；DB 迁移阶段不改原身份文件（现为 664）。秘密不进镜像、源码或构建日志。
- 在 230 将 next 环境数据库迁至持久化的 MySQL 8.0.46 容器。源库已核实为宿主 MySQL 8.0.46 的 `fuxi_next`（25 张表、全 InnoDB、约 3.2MB、无 view/routine/event/trigger）；停止相关写入后由运维执行方生成一致备份并下载到本机核验，完成导入和实际业务验证后，在不改变现有 systemd 运行方式的前提下切换 next 的数据库配置。目标容器保留 bridge 并仅绑定 loopback 3307，宿主 3306 与其他库保留。
- 230 在迁移窗口内暂停 next 服务；保留全部数据、会话、证书、app 现有权限和其他环境边界，不把 Pandora 演示库可清空的授权套用于 Fuxi。备份、凭据及数据库文件不入 Git。
- 数据库迁移及真实 Node 链路验收完成后，按用户授权退役 230 Node，连同其承载的用户容器与数据一并清理，其他机器 Node 保留；不得把新建 Ctrl/Web/MySQL 容器与 230 Node 业务容器混淆。Phase B Ctrl/Web/MySQL 容器稳定后，再按 systemd、PM2、进程 cwd/执行器与挂载核实 230 `wyw` 的 Miniconda 环境和旧 Fuxi 仓库依赖；仅分批清理已核实闲置项，保留仍被服务依赖的环境与目录、certs/配置/备份及其他环境；`fuxi-next` 和 Miniconda 仅在仍有依赖时保留；每批清理后核验 Ctrl/Web/API/其他 Node/DB，无明确可删项则报告无可清理项。不新增清理系统或保险测试。

## Capabilities

### New Capabilities

- `standard--container-deployment`：Ctrl/Web 的容器构建、运行拓扑和 Jenkins 构建发布流程。
- `standard--deployment-credentials`：部署配置、自动生成与人工获取密钥的生命周期，以及既有 Node 信任关系的持久化和交付。
- `standard--database-containerization`：next 数据库的备份落地、MySQL 容器持久化、迁移与切换验收。

### Modified Capabilities

暂无；不改变既有业务表行为和 Node/Web 对外功能。

## Impact

主要涉及 Ctrl 仓库部署配置、数据库迁移工具及流水线；Web 仓库参与静态产物构建和运行配置适配，Node 仓库首先只读核对现有分发契约。正式设计以现场与 DSH 调研证据为准。

现场已直连确认源库为 MySQL 8.0.46 的 `fuxi_next`，共 25 张 InnoDB 表；next Ctrl 与写库旁挂已暂停，其他环境、Node、Web 及主机 MySQL 保持运行。一致备份已下载到本机 `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z`，压缩完整性及两端 SHA-256 一致。备份源端位于 `/home/wyw/fuxi-db-backups/next-20261210T092633Z`；230 目标实例尚未恢复或切换数据库（本机恢复验证已完成）。

`/data` 虽显示 98 GiB 可用，但目录访问和创建返回 EIO，内核存在 sdb1 的 EXT4 目录读取与空闲块信息错误；不在异常挂载上放置唯一备份或数据库卷，不执行在线文件系统修复。design、specs、test-plan 已按 Anvil 顺序写入；独立 review 已开展，修订状态见 review.md，不将调研或计划勾为实现完成。
