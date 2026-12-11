# standard--container-deployment Specification

## Purpose

定义 Fuxi Ctrl 服务及 Web 运行镜像的容器构建、230 网络边界和 Jenkins 完整 CICD，使源码版本、镜像和实际运行实例可对应，并保留 Node 链路、调度及既有 Web 访问行为。本 goal 按阶段实际完成构建、部署与验收，不再额外要求部署批准；其他机器 Node 保持原运行，不容器化；230 Node 在迁移验收后按用户授权退役。

## Requirements

### Requirement: 服务与静态产物可重复构建

Ctrl 与 Web SHALL 从明确记录的源码版本构建容器镜像。Web SHALL 包含发布构建的静态产物及所需的同源 API 代理行为；运行时 MUST NOT 依赖开发服务器。镜像 MUST NOT 包含真实配置秘密、私钥或本机数据库。

#### Scenario: 按指定版本构建

- **WHEN** Jenkins 检出确认的 Ctrl 与 Web 版本并执行构建
- **THEN** 得到可启动的服务及静态产物镜像，构建记录能定位两个源码版本与对应镜像，镜像中没有部署私钥、真实环境文件或业务数据库

### Requirement: 容器保留既有运行职责

Ctrl 容器 SHALL 保留 API、既有调度和 Node 链路进程的启动、看护与退出行为；Web SHALL 保留静态路由与同源 API 转发。数据库、证书信任及必要运行状态 SHALL 持久化于镜像以外。停止或重建容器 MUST NOT 留下持续使用旧配置写库的链路进程。

#### Scenario: Ctrl 启停及重建

- **WHEN** 启动、停止并重建 Ctrl 容器
- **THEN** API 与 Node 链路按既有规则运行并一同退出，重建后复用持久配置和身份，不残留旧链路进程

#### Scenario: Web 访问与转发

- **WHEN** 浏览器访问已发布 Web 的首页、Hash 深链（如 `/#/index/containers/<id>`）和 API
- **THEN** 首页与 Hash 深链返回入口页，静态资源正常，API 经既有同源路径到达对应 Ctrl，保持原认证和上游错误语义；非 Hash 的未知路径仍按现有静态 404 语义处理

### Requirement: 230 网络与部署范围

Ctrl 与 Web SHALL 在 230 使用 Linux host network，保持既有访问端口 5000/5173；MySQL SHALL 保留 bridge 并仅绑定宿主 loopback 3307；其他机器 Node SHALL 保持原运行，不容器化；230 Node 在迁移验收后按退役要求处理。部署 SHALL 只停止 next systemd Ctrl 与 next Web PM2，其他环境与 Node MUST 保持运行。

#### Scenario: 网络与访问面保持

- **WHEN** Ctrl/Web 容器在 230 启动
- **THEN** Ctrl 监听 5000、Web 监听 5173，Web 以 127.0.0.1:5000 访问 Ctrl，MySQL 仅在 127.0.0.1:3307 可达，既有访问地址不变

#### Scenario: 部署停止范围

- **WHEN** 执行 next 部署
- **THEN** 仅停止 next systemd Ctrl 与 next Web PM2；Node 与其他环境保持运行

### Requirement: Jenkins 执行真实构建发布

Jenkins SHALL 执行目标仓库已有适用检查、镜像构建、真实目标部署及部署后验证。发布目标分支、任务与环境 SHALL 为已确认的 230 next；验证失败 MUST NOT 标为部署成功，不得通过跳过业务能力或模拟部署使流水线通过。

#### Scenario: 发布完成

- **WHEN** 已确认的目标版本经 Jenkins 完成检查、构建和部署
- **THEN** 目标实例运行对应镜像，Web、Ctrl、数据库连接及 Node 链路按实际配置可用，流水线记录真实结果

### Requirement: 230 Node 退役与部署稳定后的主机清理

数据库迁移及真实 Node 链路验收完成前 SHALL 保留 230 Node；验收完成后 SHALL 按用户授权退役 230 Node，连同其承载的用户容器与数据一并清理。其他机器 Node MUST 保留。MUST NOT 将新建 Ctrl/Web/MySQL 容器与 230 Node 业务容器混淆。

Phase B Ctrl/Web/MySQL 容器稳定且 230 Node 退役后，清理 SHALL 先通过 systemd、PM2、进程 cwd/执行器及挂载核实 230 `wyw` 对 Miniconda 环境和旧 Fuxi 仓库的依赖；依赖核实完成前 MUST NOT 删除旧仓库或 Miniconda。仅删除未被引用且非保留项的闲置项。SHALL 保留仍被服务依赖的环境/目录、certs/配置/备份及其他环境；`fuxi-next` 和 Miniconda 仅在仍有依赖时保留；每批清理后 SHALL 实际核验 Ctrl/Web/API/其他 Node/DB。无明确可删项时 SHALL 报告无可清理项，MUST NOT 为清理新增系统或保险测试。

#### Scenario: 230 Node 退役

- **WHEN** 数据库迁移及真实 Node 链路验收已完成，230 Node 不再为迁移验收所需
- **THEN** 只停用/移除 230 Node 及其业务容器与数据，其他机器 Node 保留；新建 Ctrl/Web/MySQL 容器未被删除

#### Scenario: 依赖核实与候选

- **WHEN** 230 Node 退役后准备清理旧仓库或 Miniconda
- **THEN** 记录 systemd、PM2、进程 cwd/执行器与挂载的依赖，只把未被引用且非保留项列为候选；依赖核实完成前不删除

#### Scenario: 分批清理与稳定性

- **WHEN** 删除一批已核实闲置的环境或旧仓库
- **THEN** 清理后 Ctrl、Web、API、其他 Node 与 DB 核验正常；无明确可删项时报告无可清理项，不执行删除
