# Tasks

## 1. 数据库迁移与切换

- [x] 1.1 完成停写备份下载及本机恢复验证；核对 `standard--database-containerization / 迁移之前备份先落本机 / 完成迁移前置备份` 的两端 SHA-256、25 表计数与 CHECK TABLE 报告。
- [x] 1.2 创建仅 loopback 3307 可达的 MySQL 8.0.46 持久化容器，导入并核对结构、外键、逐表计数、参数及应用授权，重建容器再次核对；对应 `standard--database-containerization / MySQL 数据独立持久化 / 数据库容器重建`。
- [x] 1.3 将 next API 与链路进程统一切到 3307，核验保留会话、真实 Node 写入与 last_seen_at 推进、源 3306 及其他服务保持可用；对应 `standard--database-containerization / 导入核验后切换实际 next 服务 / next 数据库切换`。

## 2. 容器镜像及身份材料

- [x] 2.1 完成 Ctrl/Web Dockerfile 与排除清单，实际构建并核对源码 label、运行产物及秘密文件排除；对应 `standard--container-deployment / 服务与静态产物可重复构建 / 按指定版本构建`。
- [x] 2.2 接入持久化配置及身份材料，核对既有 CA、pin、internal_token 副本权限与重启后摘要，验证 Node 信任路径及首次初始化机制；对应 `standard--deployment-credentials / 自动生成的身份材料持久复用 / 首次初始化及后续重建`、`首次接入的 CA 公钥与凭据分发 / 首次 Node 接入`、`凭据与副本权限`。
- [x] 2.3 完成 host network 下 Ctrl/Web 启停及同源转发，核验 WSS 子进程退出、Web 入口与实际 Node 重连；对应 `standard--container-deployment / 容器保留既有运行职责 / Ctrl 启停及重建`、`Web 访问与转发` 及 `230 网络与部署范围 / 网络与访问面保持`、`部署停止范围`。

## 3. Jenkins 完整 CI/CD

- [x] 3.1 在现有 Jenkins 配置 Fuxi 独立任务、双仓检出与凭据绑定，运行原有 Ctrl/Web 检查及构建；核对镜像、Git、日志未包含秘密，目标 env 权限正确；对应 `standard--deployment-credentials / 配置与秘密通过部署渠道提供 / 人工材料交付`、`Node 信任材料交付`。
- [x] 3.2 实际执行 Fuxi-Next-CICD 完整流水线，在 230 构建、部署并核对运行容器版本、HTTPS 入口及 API；对应 `standard--container-deployment / Jenkins 执行真实构建发布 / 发布完成`。
- [ ] 3.3 核对全部场景实现及验收证据，完成必要文档和提交；通过官方 verify 后同步主规格与映射。

## 4. 230 Node 退役与部署稳定后的主机清理

- [x] 4.1 数据库迁移及真实 Node 链路验收完成后，按用户授权退役 230 Node 及其业务容器/数据，保护 fuxi-next-ctrl/fuxi-next-web/fuxi-next-mysql 及其他机器 Node，核验 Ctrl/Web/API/其他 Node/DB 正常；对应 `standard--container-deployment / 230 Node 退役与部署稳定后的主机清理 / 230 Node 退役`。
- [x] 4.2 Phase B Ctrl/Web/MySQL 容器稳定后，按 systemd/PM2/proc cwd/执行器/挂载核实依赖，分批清理已核实闲置的旧 Fuxi 仓库和 Miniconda；保留仍被服务依赖的环境/目录、certs/配置/备份及其他环境；每批核验 Ctrl/Web/API/其他 Node/DB，无可删项则记录；对应 `standard--container-deployment / 230 Node 退役与部署稳定后的主机清理 / 依赖核实与候选`、`分批清理与稳定性`。

## Workflow follow-up

- 实际交付核验完成后归档本变更，保留 Jenkins 构建与部署证据。
