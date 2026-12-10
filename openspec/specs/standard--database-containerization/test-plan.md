# standard--database-containerization Test Plan

Spec: [spec.md](spec.md)

## Current Mapping

### Requirement: 迁移之前备份先落本机

#### Scenario: 完成迁移前置备份

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\next-20261210T092633Z\restore-verification.json`::`status=restored_and_verified`、25 表逐表计数、`check_table` 全 OK
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`backup`（`remote_gzip`、`local_dir`、`sha256`、`restore_verification`、`restore_status`、`backup_recreated=false`）
- Assertion scope: `restore-verification.json` 断言恢复状态、25 表逐表计数与 `check_table` 全 OK；`migration-result.json::backup` 断言源/本机路径、SHA-256、恢复验证引用、`restore_status` 与非重建标记。

### Requirement: MySQL 数据独立持久化

#### Scenario: 数据库容器重建

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target`（`container=fuxi-next-mysql`、`volume=fuxi-next-mysql-data`、`bind=127.0.0.1:3307`、`server_version=8.0.46`、`tables=25`、`ddl.identical_to_source=true`、`check_table=all_25_ok`）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target.rebuild_same_volume`（`done=true`、`table_count=25`、`counts_match=true`、`check_all_ok=true`、`app_connection=true`、`grants_preserved=true`）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`target.app_grants`（仅 USAGE + `fuxi_next.*`）、`fuxi_db_absent=true`、`target.app_mysql_select_1=true`、`target.app_pymysql_select_1=true`
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`preserved`（`source_3306_available`、`source_fuxi_db_present`、`source_grants_unchanged`）
- Assertion scope: `target` 断言容器/命名卷/loopback 绑定/版本/25 表/DDL 与源一致/CHECK 全 OK；`rebuild_same_volume` 断言同卷重建后表数、计数、CHECK、应用连接与授权保持；`app_grants` 断言仅 USAGE + `fuxi_next.*`，`fuxi` 不存在，MySQL 与 pymysql 的 `SELECT 1` 成功；`preserved` 断言源 3306、`fuxi`、源授权保留。

### Requirement: 导入核验后切换实际 next 服务

#### Scenario: next 数据库切换

- Test/check:
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`cutover`（`changed_keys` 仅 SQLPORT 3306→3307、`service_active`、`docs_status=200`、`session_permissions_status=200`、`target_processlist_app_connections`、`node_links`、`last_seen_current`）
  - [X] `E:\AI\Fuxi-backups\230-next\retirement-result.json`::`verification`（`machines_only_7`、machine 7 online/last_seen advanced；退役后 Ctrl 200/Web 200/API 401/3307 可用）
  - [X] `E:\AI\Fuxi-backups\230-next\migration-result.json`::`preserved`（`source_3306_available`、`source_fuxi_db_present`、`source_grants_unchanged`）
- Assertion scope: `cutover` 断言仅 SQLPORT 变为 3307、服务 active、`/docs` 200、保留会话权限 200、3307 有应用连接、Node 链路建立、last_seen 更新；退役报告断言 machine 7 在线/last_seen 推进、Ctrl/Web/API/3307 正常；`preserved` 断言源 3306、`fuxi`、源授权保留。
