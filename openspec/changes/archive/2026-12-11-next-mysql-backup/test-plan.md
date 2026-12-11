# Test Plan

<!-- 仅作场景到测试/检查的映射。复选框表示映射已确认有效，不代表已执行。 -->

## standard--database-backup

### Requirement: 宿主机经 TCP 备份目标数据库

#### Scenario: 定时任务执行备份

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_success_writes_atomic_gzip_and_uses_tcp_args`
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/backup-next-mysql.sh::mysqldump` 聚合参数（`--protocol=TCP`、`--host=127.0.0.1`、`--port=3307`、`--databases fuxi_next`、`--single-transaction`、`--quick`、`--routines`、`--events`、`--triggers`、`--hex-blob`、`--no-tablespaces`、`--set-gtid-purged=OFF`）
- Assertion scope: fake `mysqldump` 记录 argv，断言 TCP/端口/库名/选项齐全；成功产物存在。
- Coverage note: 不连接真实数据库；真实 TCP 连接由父代理安装前现场执行一次核验。

#### Scenario: 连接或导出失败

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_failed_dump_preserves_existing_backups_and_returns_nonzero`
- Assertion scope: fake `mysqldump` 非零退出时脚本非零；没有新增最终 `.sql.gz`；既有备份数量/字节不变；无 `.part` 残留。
- Coverage note: 不注入真实网络故障。

### Requirement: 原子压缩与完整性验证

#### Scenario: 成功生成备份

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_success_writes_atomic_gzip_and_uses_tcp_args`
- Assertion scope: 成功文件非空、`gzip -t` 通过、至少一个 `CREATE TABLE`、权限 600。
- Coverage note: gzip 使用真实 `gzip`；fake 数据覆盖内容检查。

#### Scenario: 损坏或空产物

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_empty_dump_is_rejected_without_replacing_backups`
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_corrupt_gzip_is_rejected_without_replacing_backups`
- Assertion scope: 空 dump 或实际 gzip 校验失败返回非零；无最终新文件，无 `.part`，旧备份保留。

### Requirement: 成功后才执行有界保留

#### Scenario: 超过保留数量

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_successful_dump_retains_exact_newest_file_set[7-6]`
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_successful_dump_retains_exact_newest_file_set[2-1]`
- Assertion scope: 预置 9 份匹配文件和 1 份非匹配历史文件；参数化 `RETENTION_COUNT=7` 与 `2`，断言保留集合精确等于新产物加最旧的超额文件被删除后的最新旧文件集合，非匹配文件原位保留。
- Coverage note: 按 mtime 排序；不运行真实数据库。

#### Scenario: 备份失败

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_failed_dump_preserves_existing_backups_and_returns_nonzero`
- Assertion scope: 失败时不做保留清理，匹配旧文件和非匹配历史文件都保持字节与 mtime 不变。

### Requirement: 凭据与配置边界

#### Scenario: 凭据文件权限过宽

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_rejects_broad_defaults_file_permissions`
- Assertion scope: defaults 文件 644 时脚本非零，且不调用 fake `mysqldump`、不生成备份，stdout/stderr 不含 defaults 内容中的口令。

#### Scenario: 正常执行

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_success_writes_atomic_gzip_and_uses_tcp_args`
- Assertion scope: fake 记录 argv 中无 `--password`/`-p` 或 secret 值；stdout/stderr 不含 defaults 文件中的口令。

### Requirement: 每日可配置调度

#### Scenario: 默认调度

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py::test_systemd_timer_defaults_to_daily_0320_and_persistent`
- Assertion scope: timer 文件含 `OnCalendar=*-*-* 03:20:00 Asia/Shanghai`、`Persistent=true`、`RandomizedDelaySec=10m`，service 为 `Type=oneshot` 且用户为 `wyw`。

#### Scenario: 安装与首次真实备份

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/README.md::安装与首次真实备份`
- Assertion scope: service/timer 已安装并启用，首次真实 `fuxi_next` 备份通过 gzip/内容检查，timer 进入每日调度。

#### Scenario: 调整调度

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/README.md::调整备份调度`（drop-in 指令）
- Assertion scope: 文档提供 `systemctl edit fuxi-next-mysql-backup.timer`，且 drop-in 示例先用空 `OnCalendar=` 清空旧值再追加带 `Asia/Shanghai` 的新值。

### Requirement: Binlog 保留 90 天

#### Scenario: 应用并核对 90 天保留

- Test/check:
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/configure-binlog-retention.sql`（`SET PERSIST binlog_expire_logs_seconds=7776000`；`SET PERSIST binlog_expire_logs_auto_purge=ON`）
  - [X] `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/README.md::Binlog 保留 90 天`（root.cnf + TCP 127.0.0.1:3307 重定向命令）
  - [X] live 3307：`SHOW GLOBAL VARIABLES WHERE Variable_name IN ('binlog_expire_logs_seconds','binlog_expire_logs_auto_purge')` 与 `SELECT VARIABLE_NAME,VARIABLE_VALUE FROM performance_schema.persisted_variables WHERE VARIABLE_NAME IN (...)`
- Assertion scope: live 与 persisted 两个来源均为 90 天（7776000 秒）且 auto_purge=ON；SQL 不含 PURGE/RESET，不操作旧 3306；实际清理随 binlog 过期/轮转而非固定墙钟任务。
