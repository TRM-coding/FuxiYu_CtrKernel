# Tasks

## 1. 宿主机备份脚本和调度

- [x] 1.1 核对 `standard--database-backup / 宿主机经 TCP 备份目标数据库 / 定时任务执行备份`、`连接或导出失败`，运行备份 pytest 全部定向用例及 `bash -n`，确认脚本、凭据参数和文档一致。
- [x] 1.2 核对 `standard--database-backup / 原子压缩与完整性验证 / 成功生成备份`、`损坏或空产物`，以及 `成功后才执行有界保留 / 超过保留数量`、`备份失败`、`凭据与配置边界 / 凭据文件权限过宽`、`正常执行` 的实际测试断言与运行结果。

## 2. 安装与真实验收

- [x] 2.1 安装备份脚本、非秘密配置及 systemd service/timer；对照 `standard--database-backup / 每日可配置调度 / 默认调度`、`调整调度`，用 `systemd-analyze verify` 和 `systemctl list-timers` 核对北京时间与启用状态。
- [x] 2.2 按 `standard--database-backup / 每日可配置调度 / 安装与首次真实备份` 启动一次 service，确认宿主 TCP 导出、成功退出、gzip/建表内容及文件权限；下载并用隔离 MySQL 8.0.46 恢复检查，核验后移除临时 SQL 容器与卷。
- [x] 2.3 按 `standard--database-backup / Binlog 保留 90 天 / 应用并核对 90 天保留` 执行 Global SQL；通过宿主机 TCP 3307 的全局变量和持久化变量查询，确认 `binlog_expire_logs_seconds=7776000` 与 `binlog_expire_logs_auto_purge=ON`。

## Workflow follow-up

- 官方 verify 后同步主规格与 Anvil test-plan sidecar，归档变更并提交推送。
