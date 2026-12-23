# standard--database-containerization Specification

## Purpose

定义 230 上 next 数据库迁入 MySQL 容器的执行边界，确保源库现场被准确识别、备份先下载到本机、导入数据经核验，并让 next 服务实际使用持久化容器数据库。

## Requirements

### Requirement: 迁移之前备份先落本机

迁移 SHALL 先核实 next 实际源库、版本、表及所有写入进程，暂停有关写入后在停写窗口内生成一致备份，并先下载到本机核实非空、传输校验与可恢复性，再进行目标导入和切换。备份由运维执行方完成，MUST NOT 并发重复备份。MUST NOT 假设源库为本地开发 SQLite，也不得清空业务数据替代迁移。备份 MUST NOT 入 Git。

#### Scenario: 完成迁移前置备份

- **WHEN** 即将迁移 230 的 next 数据库
- **THEN** 相关写入已暂停，准确源库的备份已在本机可读取且传输校验一致，并经恢复验证；备份处于停写窗口内；此前不进行目标切换或破坏源库

### Requirement: MySQL 数据独立持久化

next 的 MySQL SHALL 在容器中运行，业务数据保存于持久化存储，沿用 next 现有应用账号与凭据；账号权限 SHALL 保留 next 实际所需权限，不继承与 next 无关的跨库授权。版本及字符集 SHALL 与源数据、模型和实际驱动兼容；数据库地址与凭据通过运行配置交付，不写入应用镜像。容器 SHALL 只绑定宿主 loopback 的 3307，宿主 3306 与其他环境数据库 MUST 保持可用，不得被停止、改绑或替换。

#### Scenario: 数据库容器重建

- **WHEN** 使用同一持久化存储停止并重建 next 的 MySQL 容器
- **THEN** 已导入的数据仍存在，应用账号可以连接，其他环境的数据和连接不受影响

### Requirement: 导入核验后切换实际 next 服务

导入 SHALL 核对表结构、记录量、主外键关系和应用所需字段，并验证真实应用读写、认证及 Node 状态落库。确认后 SHALL 在不改变 next 现有 systemd 运行方式的前提下，将 API 与其链路进程的数据库配置统一切换到目标 MySQL。验证失败 MUST NOT 标为迁移完成，不得让 API 与链路分别写入新旧两个数据库。

#### Scenario: next 数据库切换

- **WHEN** 备份已在本机落地、目标导入及核验通过，恢复 next 服务
- **THEN** API 与链路进程都实际使用容器 MySQL，原有数据可读、业务写入及 Node 状态更新正常，迁移结果记录目标实例与核验结果
