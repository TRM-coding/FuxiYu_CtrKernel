# standard--database-backup Specification

## Purpose
定义容器 MySQL 的宿主机侧每日逻辑备份：只备份 `fuxi_next`，产物可验证、原子落盘，并在成功后才执行有界保留。

## Requirements

### Requirement: 宿主机经 TCP 备份目标数据库

备份 SHALL 由宿主机已安装的 `mysqldump` 通过 TCP `127.0.0.1:3307` 发起，只导出 `fuxi_next`。MUST NOT 通过 `docker exec` 在容器内生成备份。凭据 MUST 从现有受限 defaults-extra-file 读取，不得作为命令行参数或日志内容出现。

#### Scenario: 定时任务执行备份

- **WHEN** systemd timer 触发备份 service
- **THEN** 宿主 `mysqldump` 经 TCP 连接到 `127.0.0.1:3307`，以 `--databases fuxi_next` 和既有 app 凭据执行一次逻辑导出

#### Scenario: 连接或导出失败

- **WHEN** 数据库不可达、认证失败或 `mysqldump` 非零退出
- **THEN** 脚本以非零状态失败，不生成可用备份文件，也不删除既有备份

### Requirement: 原子压缩与完整性验证

备份 SHALL 先写入备份目录内的临时文件；只有在 gzip 完整性检查和内容检查通过后，才原子改名为最终 `.sql.gz` 文件。最终文件 SHALL 为 600 权限。任何失败 MUST 清理本次临时文件且保留旧备份。

#### Scenario: 成功生成备份

- **WHEN** `mysqldump` 成功且压缩数据完整
- **THEN** 临时文件通过 `gzip -t` 和至少一个 `CREATE TABLE` 检查后原子改名，最终文件非空且权限为 600

#### Scenario: 损坏或空产物

- **WHEN** 压缩流损坏、产物为空或没有建表语句
- **THEN** 脚本非零退出，删除本次临时产物，既有备份数量和内容不变

### Requirement: 成功后才执行有界保留

脚本 SHALL 在成功生成并验证新备份后，才按配置清理超出保留数量的旧成功备份。默认保留 7 份最近每日备份；失败 MUST NOT 触发任何清理。保留策略 MUST 只匹配本脚本的每日文件，不影响备份目录内其他历史文件。

#### Scenario: 超过保留数量

- **WHEN** 新备份成功且匹配的每日备份超过配置数量
- **THEN** 只删除最旧的超额匹配文件，保留最近配置数量及所有非匹配文件

#### Scenario: 备份失败

- **WHEN** 任一步失败
- **THEN** 不删除任何既有备份，脚本以非零状态退出

### Requirement: 凭据与配置边界

defaults-extra-file SHALL 位于宿主机受限路径且权限不得宽于 600；配置 SHALL 只包含非秘密的路径、连接、库名、保留和调度参数，不得包含口令。日志 MUST NOT 输出口令或完整 defaults 文件内容。

#### Scenario: 凭据文件权限过宽

- **WHEN** defaults-extra-file 权限不是 600 或 400
- **THEN** 脚本拒绝运行并明确失败，不读取或打印其内容

#### Scenario: 正常执行

- **WHEN** 使用既有 600 权限 app defaults 文件运行
- **THEN** 进程参数和日志 MUST NOT 包含口令值或完整 defaults 文件内容

### Requirement: 每日可配置调度

实现 SHALL 提供 systemd oneshot service 和 timer；默认按 `Asia/Shanghai` 每日 03:20 运行，支持通过 timer drop-in 调整时间，timer SHALL 使用 `Persistent=true` 且允许有限随机延迟。安装、启用 timer 与首次真实备份属于交付范围。

#### Scenario: 默认调度

- **WHEN** 按文档安装并启用 timer
- **THEN** timer 按 `Asia/Shanghai` 每日 03:20 触发对应 oneshot service，错过时按 `Persistent=true` 补跑

#### Scenario: 安装与首次真实备份

- **WHEN** 安装 service/timer 并手动启动一次 service
- **THEN** 完成一次真实的 `fuxi_next` TCP 备份，产物通过 gzip/内容检查，且 timer 进入每日调度

#### Scenario: 调整调度

- **WHEN** 运维使用 timer drop-in 修改 `OnCalendar`
- **THEN** 无需修改备份脚本或数据库配置即可改变每日执行时间

### Requirement: Binlog 保留 90 天

交付 SHALL 提供幂等 SQL，通过 `127.0.0.1:3307` 的既有 root defaults 执行 `SET PERSIST binlog_expire_logs_seconds = 7776000` 和 `SET PERSIST binlog_expire_logs_auto_purge = ON`。该 SQL MUST NOT 包含 `PURGE BINARY LOGS`、`RESET`，MUST NOT 操作旧 3306。实际清理由 MySQL 在 binlog 过期/轮转时自动执行，不是固定墙钟定时任务。

#### Scenario: 应用并核对 90 天保留

- **WHEN** 使用 root defaults 经 TCP 3307 执行 `configure-binlog-retention.sql`
- **THEN** `SHOW GLOBAL VARIABLES` 与 `performance_schema.persisted_variables` 均返回 7776000 秒和 `auto_purge=ON`，且未执行 PURGE/RESET 或修改旧 3306
