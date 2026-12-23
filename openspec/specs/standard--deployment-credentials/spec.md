# standard--deployment-credentials Specification

## Purpose

定义容器部署中的配置和密钥生命周期，区分可自动生成与必须人工获取的材料，复用 Fuxi 既有 Ctrl、Web、Node 信任和分发方式，避免部署重建破坏已有身份。

## Requirements

### Requirement: 自动生成的身份材料持久复用

现有机制支持自动生成的证书及密钥 SHALL 在缺失且满足初始化条件时生成，并保存到持久化位置。重启、镜像升级和容器重建 SHALL 复用已有材料。Node 已固定的信任关系 MUST NOT 因流水线重新构建而被无提示替换。

#### Scenario: 首次初始化及后续重建

- **WHEN** 首次部署需要生成身份材料，并在完成注册后重建容器
- **THEN** 首次材料可正常生成及持久化，后续重建复用同一身份，已有 Ctrl/Node 连接不因无意换钥而失效

### Requirement: 配置与秘密通过部署渠道提供

部署 SHALL 明确列出自动生成、人工获取和普通配置的类别、提供者、接收者及保存位置。人工获取的材料 SHALL 通过选定 Jenkins 的凭据或目标机受限配置提供，MUST NOT 提交源码、打入镜像或输出完整秘密到构建日志。应用及 Node 使用所需材料时 SHALL 保持既有校验规则。

#### Scenario: 人工材料交付

- **WHEN** 部署需要 SMTP 授权、发布访问凭据或其他无法由应用自行签发的材料
- **THEN** 文档说明获取和配置入口，Jenkins 或目标机提供运行所需值，源码、镜像及日志不包含秘密明文

#### Scenario: Node 信任材料交付

- **WHEN** 容器中的 Ctrl 与既有 Node 建立或恢复连接
- **THEN** 通过核实后的现有 uid/pin 注册与证书固定流程获取所需材料，不新增关闭身份或证书校验的旁路；现有 TOFU 首连取证与 pin 固定属于既定机制，不视为旁路

### Requirement: 首次接入的 CA 公钥与凭据分发

首次 Node 接入前，其 `NODE_CTRL_CA_FILE` SHALL 已由运维预置当前 Ctrl CA 公钥文件；Ctrl 注册 API 只自动下发 uid 与 pin，MUST NOT 被描述为自动下发 CA。Ctrl CA 私钥 SHALL 永远留在 Ctrl。SMTP 授权与 Jenkins SSH 凭据 SHALL 人工提供；Jenkins SSH 可复用现有 230 key；MUST NOT 新增分发系统。复制身份材料后目标副本 SHALL 收紧为 0600；数据库迁移阶段 MUST NOT 改动原身份文件（Ctrl 原件为 664，Web 原件保持现有权限）。

#### Scenario: 首次 Node 接入

- **WHEN** 新 Node 首次注册
- **THEN** 运维已把 Ctrl CA 公钥放到 Node 的 `NODE_CTRL_CA_FILE`；注册只自动取得 uid/pin，CA 私钥不入 Node

#### Scenario: 凭据与副本权限

- **WHEN** 部署复制证书/私钥到容器卷或目标
- **THEN** 目标副本为 0600，Ctrl 原身份文件保持 664，Web 原身份文件保持现有权限，数据库迁移阶段不改动原身份文件；SMTP 与 Jenkins SSH 凭据由人工导入，可复用 230 key，不新增分发系统
