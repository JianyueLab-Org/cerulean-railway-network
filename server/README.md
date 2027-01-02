# CRN 联机服务端

Windows 开发环境使用 Node.js 22.18+、TypeScript 和 Docker MySQL 8.4。远端 Linux 服务器请直接使用[公网联测部署](PLAYTEST.md)和 [Compose](compose.host.yaml)，不要使用本地开发配置。参见[协议](../protocols/room-v1.md)与[驾驶端安装](../client/driver/README.md)。客户端和 Lua 都不连接 MySQL。

## 本地启动

首次在仓库根目录执行以下 PowerShell 命令。需要科隆至亚琛和纽伦堡至维尔茨堡两份采集（默认 `datas/crn-route-20270101T172654Z-001.jsonl` 和 `datas/crn-route-20270102T081104Z-001.jsonl`），也可向 `seed.ts` 传入两个对应的路径。每条线路取一个房间，目录按 [playtest-v2.tsv](../protocols/playtest-v2.tsv) 校验。旧单场景联测库保留原记录并升级车型目录到 2；不迁移更早的多房间结构。

已有普通司机会在新房间 `preparing` 阶段获得该线路的普通司机资格，不复制调度员权限。`node server/src/seed.ts --enrol-existing` 可显式补齐旧联测库遗漏的司机成员，正常启动不带此参数。新的邀请注册对两个开放场景生效。`./client/driver/build.ps1` 会把目录同步到 Lua 脚本目录，若原本地 EXE 被占用则输出到 `bin/multiscene/`。

```powershell
.\server\prepare-dev.ps1
docker compose -f server/compose.yaml up -d --wait db
docker compose -f server/compose.yaml cp db:/var/lib/mysql/ca.pem server/.local/mysql-ca.pem
Push-Location server
npm ci
npm run build
npm test
Pop-Location
node server/src/seed.ts
node server/src/index.ts
```

开发服务器默认 `wss://127.0.0.1:28443/crn`，数据库只在 `127.0.0.1:33306`。在另一个终端执行 `./client/driver/build.ps1` 生成带本机公开证书的驾驶端，邀请保存在 `server/.local/invite`。只在测试库运行 `node server/tests/live.ts`、`./client/driver/build.ps1 -Test`，两者会注册随机的 `.invalid` 测试账号、追加事件及测试数据。后者需要 `texlua`。关闭服务用 Ctrl+C，停止本机数据库用 `docker compose -f server/compose.yaml stop db`。

## 生成联测包

准备上述线路样本、`datas/crn-br406-preview-v1.tsv`（见[生成方法](../luas/CRNCollector/README.md#准备映射表)）和服务端 npm 依赖。在 Windows 根目录执行 [package-playtest.ps1](../package-playtest.ps1)。脚本从线路样本中仅导出两类设备 GUID、编号和修订，按类别内 GUID 排序分配短 ID。它会更新 `datas/crn-server-playtest.zip` 和 `datas/crn-driver-playtest.zip`，不打包 `.local`、`.host`、证书、原始采集、地图或游戏资源。只把服务端 ZIP 上传到另一台主机。部署后单独分发该主机的公开证书与邀请码。

## 初始化

使用空的、已授权的 MySQL 8.4 数据库，字符集 `utf8mb4`，严格 SQL 模式。每个连接将时区设为 UTC。迁移账号需要建表、索引、引用、创建和执行存储过程等权限；脚本不创建库或账号，不切换库、不删表、不覆盖现有结构。MySQL DDL 不是整体事务，先在空测试库验证，失败后先核对已建立对象，不要盲目重跑。

在仓库根目录启动 MySQL 命令行客户端，连接并选定目标库后按顺序执行。`SOURCE` 和 `DELIMITER` 是客户端指令，不能把整个文件当作一条 SQL 交给驱动。

```sql
SELECT DATABASE(), VERSION(), @@sql_mode;
SET time_zone = '+00:00';
SOURCE server/sql/001_initial.sql
SOURCE server/sql/002_room_commands.sql
SOURCE server/sql/003_room_sync.sql
```

1. [表与约束](sql/001_initial.sql)：10 张表。`users`、`route_versions`、`route_devices`、`route_device_values`、`rooms`、`room_members`、`room_devices`、`room_events`、`trains`、`positions`。
2. [命令事务](sql/002_room_commands.sql)：`set_room_device`、`claim_train`、`release_train`。`lock_room_command` 是这些过程内部的加锁辅助过程，不是客户端 API。
3. [开房与同步](sql/003_room_sync.sql)：`open_room`、`join_room`、`read_room_snapshot`、`read_room_events`、`save_position_batch`。

过程使用 `SQL SECURITY INVOKER`，仅允许受信服务端持有数据库凭据；运行账号按实际调用授予所需表读写和过程执行权限，不需要 DDL 或管理权限。过程自行开始/提交事务，调用时不要嵌入另一个事务。驱动须读取全部结果集，保持 `BIGINT UNSIGNED` 精度，绑定参数而非拼接 SQL。死锁或连接中断导致结果未知时，用同一请求 ID 与原始内容重试命令，先确认是否已提交。

密码由服务端成熟的 Argon2id 库加盐哈希并验证，建议起始参数 `m=65536 KiB, t=3, p=1`，按部署机器压测，至少 16 字节随机盐、32 字节输出。`password_hash` 只存含参数和盐的 PHC 字符串，数据库检查外形，不代替库校验。邮箱应用层先验证、规范化；数据库唯一约束忽略大小写、区分重音。禁止在日志、房间快照及事件中包含密码、哈希或访问令牌。测试中的占位哈希不可用于登录。

## 运行顺序

1. 先将核准的 `routeId + revision` 写入 `route_versions`，按发布包填充 `route_devices`，映射设备种类、稳定短 ID 和 32 位大写原始 GUID。设备号可空、可重复，原始 `anchor:` 回退不直接发布。`route_device_values` 是逐设备允许的值，`is_initial=1` 最多一项。未经标定不要假设档位、左右方向或灯色。发布后的目录不原地修改。车型引用另按房间固定的车型库修订核验，不把资源路径写入事件。
2. 新建 `rooms`，默认 `preparing`。`CALL open_room(?)` 从固定修订复制整套初始状态，未知为 `NULL`，初始版本为 0。空目录拒绝开房。`rooms.route_id` 唯一且与版本复合外键绑定，**一个场景只有一个房间**，不能通过换修订再开一间。关闭状态仍保留该唯一记录。
3. 按服务端准入策略预置 `room_members`，默认司机，调度员需另行授权。`CALL join_room(?,?,?,?,?)` 参数为房间、已认证用户、线路包路径、线路修订、车型库修订；返回角色和递增的连接代次。重复登录替换旧连接，重连不创建新列车。`session_epoch` 不是凭证或在线状态。
4. `CALL read_room_snapshot(?)` 同一只读一致性快照返回三个结果集：房间版本和序列、全量设备、活动列车及最新落库位姿。`CALL read_room_events(?,?)` 传房间和已应用序号，先返回 `through_seq`，再返回至该上界的最多 256 条有序事件。按最后实际收到的序号续取，**不能把上界直接当成已应用序号**。两个读过程都只供已通过鉴权的房间服务使用。
5. `CALL set_room_device(?,?,?,?,?,?,?,?)` 参数为房间、调度员、代次、请求 UUID、类型、短 ID、该设备期望的 `changed_seq`、目标值。用目标值而非 `toggle`。命令事务先锁房间，再检查用户和代次，变更状态、追加事件、推进房间序号，提交后才广播。相同请求重放返回 `replayed=1`，不重新执行；不同内容拒绝。不同设备可使用各自的旧版本，即使全局序号更高。允许值缺失触发外键错误，映射为 `VALUE_NOT_ALLOWED`。
6. `CALL claim_train(?,?,?,?,?,?,?,?,?,?)` 参数为房间、司机、代次、请求 UUID、`spawnId`、首次司机位车序、编组数组、首帧序号、逐车姿态和速度。`train_id` 为服务器分配的实体 ID，`seat_car_index` 仅为首次认领记录。`CALL release_train(?,?,?,?,?,?)` 参数为房间、原车主、当前代次、请求 UUID、确切列车 ID 和原因。`timeout`、`room_closed` 仅可由服务器内部清理任务提交。关房时先在服务端停止接纳新加入和写命令，逐车释放后再将 `rooms.status` 置为 `closed`。不物理删除仍被历史记录引用的车、成员或账号。

## 位置与保留

建议以 10 Hz 接收和转发最新有效状态，以 5 秒为周期按房间调用一次 `save_position_batch(room_id, sampled_at, samples)`。计时、去重、位置合理性、成员在线状态和所有权验证由服务端负责。`sampled_at` 是服务端 UTC 毫秒时间，每批每个在线且有新鲜游戏位置的玩家最多一行；独立调度台无游戏坐标，不虚构零坐标。步行与列车独立记录，下车后仍需包含名下列车的最新帧。没有新列车帧可省略 `train`。下面是服务器组装的批次示例，不是可直接接受的客户端消息：

```json
[
  {"userId":"41","epoch":"1","frameSeq":"50","activity":"walking","xCm":1100,"yCm":20,"zCm":0,"yawDeg":90,"speedMps":1.1},
  {"userId":"42","epoch":"3","frameSeq":"80","activity":"driving","cabTrainId":"900","xCm":2200,"yCm":10,"zCm":0,"yawDeg":0,"speedMps":0,
   "train":{"trainId":"900","poseSeq":"73","poses":[[2200,10,0,0,0,0],[-300,10,0,180,0,0]],"speedMps":0}}
]
```

`positions` 追加历史；`trains` 只保留最后的低频检查点，按 `(pose_epoch, pose_seq)` 防止位姿回退。高频帧不消耗 `room_seq`。同批同用户重复记录会违反主键，整批回滚，不能把批量写入当作幂等命令。返回 `positions_written`、`trains_updated`；旧连接、无权限和已失效绑定可能被过滤。首次部署建议监测批次耗时与写入量。100 名玩家连续在线一天约 172.8 万行位置，按隐私与容量策略短期保留；清理任务按 `sampled_at` 索引分批执行，尚未启用自动删除。活动房间暂不清除事件，否则会失去历史请求去重依据。

## 独立验证

仅在空的临时库 `crn_check` 内，依次执行三个迁移后执行 [场景测试](tests/mysql.sql)。它会创建模拟账号、线路、房间、列车与事件，不能用于正式库。预期末行 `CRN MySQL checks passed`。本地可用带 MySQL 8.4 镜像的 Docker 从仓库根目录复现，容器仅使用内存数据和内部 Unix socket，不发布端口：

```powershell
(Get-Content -Raw -Encoding UTF8 -LiteralPath .\server\sql\001_initial.sql,.\server\sql\002_room_commands.sql,.\server\sql\003_room_sync.sql,.\server\tests\mysql.sql) -join "`n" | docker run -i --rm --network none --pull=never --tmpfs /var/lib/mysql --user mysql --entrypoint bash mysql:8.4 -ec 'mysqld --initialize-insecure --datadir=/var/lib/mysql --log-error=/tmp/initialize.log; mysqld --daemonize --skip-networking --datadir=/var/lib/mysql --socket=/tmp/test.sock --pid-file=/tmp/test.pid --log-error=/tmp/start.log; mysqladmin --no-defaults --socket=/tmp/test.sock -uroot create crn_check; mysql --no-defaults --socket=/tmp/test.sock -uroot crn_check'
```