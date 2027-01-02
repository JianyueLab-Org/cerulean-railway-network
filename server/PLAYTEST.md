# CRN 公网联测部署

仅用于受邀朋友的小规模测试。目标是 Linux x86-64，Docker Engine、Docker Compose v2（含 `--wait`）、OpenSSL 3、POSIX sh、可从 Docker Hub 和 npm 获取依赖。无需安装 Node 或单独部署 MySQL。初次解压到独立目录，以下命令在包含 `deploy.sh` 的目录内执行。

## 首次启动

```sh
CRN_BIND=0.0.0.0 CRN_PUBLISH=28443 sh deploy.sh
```

只映射 **TCP 28443**，入口 `wss://主机地址:28443/crn`。可改 `CRN_PUBLISH`（1024 至 65535），不指定 `CRN_BIND` 时仅绑定回环地址。无需开放 80、443、3306、33306 或 UDP。建议在云安全组限制为参与者来源 IP，检查实际的 Docker 入站规则。不要向朋友提供数据库权限。单机单服务进程，不要横向扩容。

脚本构建镜像，创建独立 MySQL 8.4 持久卷，用容器内网和数据库 CA 建立 TLS，载入 `release/scene.json` 与 `release/playtest-v2.tsv` 并启动 WSS。科隆至亚琛（1353 个设备）、纽伦堡至维尔茨堡（2834 个设备）各有唯一房间。新设备状态初始未知，不是实时信号或进路测试。两个服务都应显示 `healthy`，`/health` 应列出两个场景、`vehicleCatalogRevision: 2`。

上一版单场景联测升级：先停服，备份数据库和 `.host`，在原部署目录覆盖解压新版服务器包，保留旧项目名、端口、`.host` 和数据卷，再执行上方命令。已有 `rooms.route_id` 唯一约束的版本无需重建库。新增房间首次初始化时会为原有未禁用司机补充普通司机资格，不复制调度权限。旧客户端与 v2 目录不兼容，双方需同时更新；原证书未变则继续使用。更早的多房间数据库不在自动升级范围内。

```sh
docker compose -f compose.host.yaml ps
docker compose -f compose.host.yaml logs --tail 40 api
openssl x509 -inform DER -in .host/server.cer -noout -fingerprint -sha256 -enddate
```

## 分发

1. 只把 `.host/server.cer` 公开证书从服务器取回，放在每份驾驶员包的 `CRNDriver.exe` 同级。通过可信渠道比对证书 SHA-256，例如 Windows 使用 `Get-FileHash .\server.cer`。无需安装系统根证书。客户端只接受完全相同且仍有效的证书，证书是服务器身份凭据的公开部分，部署地址可以是公网 IP 或域名。
2. 用你自己的安全终端查看 `.host/invite`，私下单独分享给参与者。邀请码仅用于注册，每人使用不同测试邮箱和独立的至少 12 位密码。没有邮件验证、找回密码或自助注销，禁止使用真实常用密码。请勿将测试邀请或密钥粘贴到工单、日志或源码。
3. 不得发送整个 `.host`，不得发送 `dev.pfx`、`db-user`、`db-root`、原始采样、数据库卷。邀请在更换前可重复使用。仅保留必要的测试记录，库中包括邮箱、位置、车辆和事件，目前不会自动过期清理。

## 停止和升级

```sh
docker compose -f compose.host.yaml stop
```

同目录重启或升级仍用首次命令和相同端口，保留 `.host` 及持久卷，不要执行 `down -v`。证书有效期 90 天，过期前停服、将 `.host/dev.pfx` 和 `.host/server.cer` 一起移到安全备份位置，重新部署并更新客户端证书。旋转注册邀请时也先停服，仅备份移走 `.host/invite`，再次运行部署脚本后用相同 `CRN_BIND`、`CRN_PUBLISH` 环境执行 `docker compose -f compose.host.yaml up -d --force-recreate --no-deps api`。不要重生成已有数据库的账号密钥。

`/health` 由同一 TLS 端口提供，返回协议、场景及当前连接数。它不是浏览器地图；自签证书会被普通浏览器提示不受信任。没有公网服务器访问权限时，只能在本机模拟部署验证，需在目标服务器检查 `ps` 及实际两端连接。