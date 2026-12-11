# Design

## Context

- `fuxi_next` 仅存在于 `fuxi-next-mysql` 容器，宿主已有 `mysqldump 8.0.46`、`gzip`、`flock`。
- 现有 app 凭据文件：`/home/wyw/fuxi-db-backups/mysql-container-runtime/app.cnf`，权限 600，包含 `user/password/host/port`；已用 `mysql --defaults-extra-file=... --protocol=TCP -h 127.0.0.1 -P 3307` 实测 `SELECT 1` 成功。
- 备份目录使用 `/home/wyw/fuxi-db-backups`；`/data` 有 EIO，保持不读取、不使用、不修复。
- 现有历史备份（如 `next-20261210T092633Z`）不能被保留策略误删。

## Goals / Non-Goals

**Goals:**

- 宿主机通过 TCP 3307 导出 `fuxi_next`，不进入容器。
- 无秘密命令行/日志；复用现有 600 defaults 文件。
- 原子压缩、完整性与内容校验、成功后保留最近 7 份每日备份。
- systemd timer 默认按 `Asia/Shanghai` 每日 03:20 调度，安装文档清晰。
- 安装、启用 service/timer 与首次真实备份已由父代理实际执行；最终 review 前不再变更远端。
- 提供容器 3307 的 90 天 binlog 保留 SQL，使用 `SET PERSIST` 且不触碰旧 3306。
- 脚本可被 pytest 用 fake `mysqldump` 完整验证成功、失败、保留、参数与权限分支。

**Non-Goals:**

- 不在最终 review 前执行进一步远端变更；安装/首次备份的实际状态记录在任务与证据中。
- 不修改数据库 schema、账号、密码、容器或运行时；
- 不备份其他数据库，不建新备份系统、监控、通知或远程存储；
- 不触碰 `/data`、GPU Node、其他服务。

## Decisions

### D1 宿主机 TCP + defaults-extra-file

`mysqldump` 使用：
`--defaults-extra-file=<app.cnf> --protocol=TCP --host=127.0.0.1 --port=3307 --databases fuxi_next`
以及 `--single-transaction --quick --routines --events --triggers --hex-blob --no-tablespaces --set-gtid-purged=OFF`。参数不含口令；`app.cnf` 只作为路径出现在 argv，权限必须为 600/400。这样不依赖容器内 client，也不使用 `docker exec`。

### D2 原子产物与校验

临时文件放在同一备份目录（保证 `mv` 同文件系统），命名含 `.part`。`mysqldump | gzip` 使用 `pipefail`；成功后 `gzip -t`、非空、至少一个 `CREATE TABLE`，再 `mv` 到 `fuxi_next-daily-<UTC时间戳>.sql.gz` 并 `chmod 600`。trap 只删除本次临时文件。

### D3 计数保留，成功后才清理

默认 `RETENTION_COUNT=7`，只匹配 `fuxi_next-daily-*.sql.gz`，按 mtime 从新到旧保留 N 个，超出的才删除。失败路径在 `mv` 之前退出，保留逻辑不执行。历史 `next-*` 等其他文件不匹配，永不被脚本清理。

### D4 systemd 调度与配置

- service 为 `Type=oneshot`，以 `wyw` 运行，`EnvironmentFile=-/etc/fuxi-next-mysql-backup.env`，脚本安装到 `/usr/local/sbin/fuxi-next-mysql-backup`。
- timer 默认 `OnCalendar=*-*-* 03:20:00 Asia/Shanghai`，`Persistent=true`，`RandomizedDelaySec=10m`；通过 drop-in 改时间。
- 配置示例只含非秘密的路径、连接、库名、文件前缀和保留参数；真实 defaults 文件不复制、不打印。

### D5 测试边界

用 pytest 在 Linux 上创建临时目录、fake `mysqldump`/可注入损坏的 `gzip` 和真实 `gzip`/`flock`，覆盖：成功产物、实际 gzip 校验失败、空内容、参数无口令、600/400 权限拒绝、失败不清理非匹配历史、参数化 `RETENTION_COUNT=7/2` 的精确保留集合、timer 默认 `Asia/Shanghai` 行。测试不连接真实数据库、不安装 systemd。

### D6 Binlog 90 天保留

- 新增 `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/configure-binlog-retention.sql`，只含两条幂等语句：
  `SET PERSIST binlog_expire_logs_seconds = 7776000;`（90 天）
  `SET PERSIST binlog_expire_logs_auto_purge = ON;`
- 用既有 600 权限 `/home/wyw/fuxi-db-backups/mysql-container-runtime/root.cnf` 经 TCP `127.0.0.1:3307` 重定向执行。
- `SET PERSIST` 同时生效并写入 `mysqld-auto.cnf`；自动清理由 MySQL 随 binlog 过期/轮转进行，不是精确墙钟定时任务。
- 不写 `PURGE BINARY LOGS`、`RESET`，不操作旧 3306，不删除任何旧数据库；旧库清理由父代理另行决策。
- live 核对走 `SHOW GLOBAL VARIABLES` + `performance_schema.persisted_variables`；本变更不新增自动测试框架，SQL 为常量交付。

## Risks / Trade-offs

| 风险 | 缓解 |
|---|---|
| app 账号缺少 `PROCESS`/tablespace 权限 | 使用 `--no-tablespaces`、`--set-gtid-purged=OFF`；以现有 app.cnf 实测连接；失败不产生可用备份 |
| 根盘空间有限 | 默认仅 7 份每日备份，成功后才清理；历史大文件不自动删除 |
| binlog 占用随写入增长 | 90 天 `SET PERSIST` + `auto_purge=ON`；实际清理随过期/轮转，不是固定墙钟任务；不执行 PURGE/RESET |
| timer 时区与宿主不一致 | `OnCalendar` 固定 `Asia/Shanghai`，文档说明默认 03:20 Asia/Shanghai，可通过 drop-in 调整 |
| 临时文件残留 | trap 清理 `.part`；只有验证通过才改名 |
| 失败后旧备份仍占空间 | 保留既有文件是明确要求；失败不清理，由运维另行处理 |
| 直接安装前误运行 | 安装/启用/首次备份必须等待独立 Anvil review 批准；本变更不提前执行 |
