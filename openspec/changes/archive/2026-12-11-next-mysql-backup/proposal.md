# Proposal

## Why

`fuxi_next` 现在只存在于 `fuxi-next-mysql` 容器；宿主机没有由 host 工具直接发起、可被 systemd 定时的逻辑备份。需要在不进入容器、不在进程参数或日志暴露口令的前提下，通过 `127.0.0.1:3307` 生成可验证、可保留的每日备份。

## What Changes

- 新增宿主机备份脚本，使用已安装的 `mysqldump` 经 TCP 端口 3307 备份 `fuxi_next`，复用现有 app 凭据 defaults-extra-file，不使用 `docker exec` 导出。
- 新增 systemd oneshot service 与每日 timer（默认可配置的日调度），以及不含秘密的环境文件示例。
- 备份先写同目录临时文件，gzip 完整性/内容校验通过后原子改名；默认保留最近 7 份成功每日备份，失败不清理旧备份。
- 新增 90 天 binlog 保留 SQL：经 3307 root defaults 执行 `SET PERSIST binlog_expire_logs_seconds=7776000` 和 `binlog_expire_logs_auto_purge=ON`；自动清理随过期/轮转，不执行 `PURGE`/`RESET`，不改旧 3306。
- 增加脚本说明、恢复/检查指引和针对脚本参数的自动化测试；安装、启用 timer 与首次真实备份已由父代理实际执行，状态记录在任务与证据中；最终 review 前不再变更远端。不修改数据库 schema/凭据，不触碰 `/data`。

## Capabilities

### New Capabilities

- `standard--database-backup`: 宿主机主动发起的 `fuxi_next` 逻辑备份、压缩产物完整性、成功保留策略、凭据边界和 90 天 binlog 自动保留。

### Modified Capabilities

无。

## Impact

- 新增 `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/backup-next-mysql.sh`、`.../systemd/fuxi-next-mysql-backup.service`、`.../systemd/fuxi-next-mysql-backup.timer`、`.../systemd/fuxi-next-mysql-backup.env.example`。
- 新增 `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/configure-binlog-retention.sql`：通过既有 root defaults 在 `127.0.0.1:3307` 执行 `SET PERSIST binlog_expire_logs_seconds=7776000` 与 `binlog_expire_logs_auto_purge=ON`；不执行 `PURGE`/`RESET`，不操作旧 3306。
- 更新 `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/README.md` 与新增 `E:/AI/Fuxi/FuxiYu_Global/scripts/mysql/tests/test_backup_next_mysql.py`。
- 运行前提是宿主机已有 `mysqldump`、`gzip`、`flock` 和现有 600 权限 app defaults 文件；不新增数据库账号或 secret 分发系统。
