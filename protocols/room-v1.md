# CRN 房间协议 v1 草案

首轮联机只开放科隆至亚琛自由漫游；**一个场景对应唯一房间**，同线路跨修订也不并开。`roomId` 是运行时服务端标识，无选房 UI。对应[服务端实现](../server/src/index.ts)、[消息约束](../server/src/messages.ts)、[数据库](../server/README.md)。表中职责是总体目标；本轮仅交付两名司机联测。当前无调度员客户端、游戏设备写入、车门动画或原生进路锁闭；设备快照中未标定值为 `null`，不是通行许可。

## 参与方

| 边界 | 职责 |
| --- | --- |
| Lua / TSW | 只在游戏线程读玩家、车型、司机座和逐车体位姿；区分原生车辆与自建代理；按本机可信映射渲染、执行设备目标并回读。 |
| 驾驶员客户端 | 登录、WSS、版本协商、将本机驾驶席绑定转换成一次认领请求、上报高频帧、插值其他列车和管理代理生命周期。 |
| 调度员客户端 | 不依赖游戏，读取同一房间快照与增量、查看状态和失败回执、向服务器请求设备目标，不直接改数据库。 |
| 服务器 | 鉴权、分配代次和列车 ID、检查角色、编组和控制权，保存权威设备、持久化所有权事件、内存转发遥测、按周期落库。 |

首版使用 Mod 目录内的固定 TSV 文件。驾驶端约 10 Hz 原子替换 `crn-link-in.tsv`，首行为 `CRN1 / 32位随机十六进制串 / Unix秒 / 请求序号 / 已知世界会话或0 / 远端列车ID或0`（斜线表示制表符），可跟八行六维姿态，末行 `END`。Lua 仅接受 3 秒以内的新请求，换图或距离超过约 1500 米不生成代理。`crn-link-out.tsv` 首行为 `CRN1 / 世界代次 / 采样序号 / 线路包路径 / X / Y / Z / Yaw / 速度 / 状态 / 本地车序列号 / 在司机位 / 首次座车 / 车数 / 列车速度`，异线为 `CRN1 / 世界代次 / outside`；每车一行，末行 `END / 随机串 / 请求序号 / 启动秒-世界代次`。状态 `none/bound/pending/removed`，仅整列原生模型消失或换图才清理；未加载视图不能单独证明原车被清理。不得传递本机对象地址、任意 Lua、资源路径或 UE 字段名。

## WSS 会话

使用 WSS `/crn` 和 UTF-8 JSON，客户端固定信任管理员提供的公开证书。首帧认证并加入场景，不另发 `room.join`；所有消息有 `v=1,type`，首帧后必须附服务器返回的 `roomId`。服务端从连接取得操作者和 `epoch`，不接受客户端自报用户和角色。密码只在 TLS 首帧传输，不入 URL、日志或本地桥。所有 `BIGINT` 标识和序号使用十进制字符串；短设备、车辆 ID、目录版本和车序用整数。请求和生成实例采用规范小写 UUIDv4。

| 消息 | 方向 | 关键字段与行为 |
| --- | --- | --- |
| `auth.register` / `auth.login` | 客户端到服务端 | `email, password, routeId, routeRevision=1, vehicleCatalogRevision=1`，注册另带 `invite`，仅创建司机。允许步行加入。 |
| `room.joined` | 服务端到客户端 | `roomId, epoch, role, userId`，旧连接立即失效。成员资格由服务端配置，不能自动升级成调度员。 |
| `room.snapshot` | 服务端到客户端 | `roomId, baseSeq, devices, trains`，带版本信息。全量替换，包含未知设备和全部活动列车；本人的列车只恢复绑定，不重复生成代理。 |
| `room.event` | 服务端到客户端 | `roomId, roomSeq, eventType, payload`，按提交顺序推送 `device.changed`、`train.claimed`、`train.released`。 |
| `room.catchup` / `room.resync` | 客户端到服务端 | 前者带 `afterSeq`，返回最多 256 个事件和 `room.watermark.throughSeq`。驾驶端遇缺口直接发后者重取全量。 |
| `player.joined` / `player.left` | 服务端到客户端 | `userId`，仅影响名单，不改变所有权；快照带 `users` 数组。 |
| `device.set` | 调度端到服务端 | `requestId, kind, deviceId, expectedSeq, value`。`kind` 为 `signal` 或 `junction`。校验设备最后变更序号和该设备的允许值。 |
| `command.result` | 服务端到发起端 | `requestId, ok`，成功返回 `roomSeq, replayed` 和适用的 `trainId`，失败返回错误码；回执不代替有序事件。 |
| `device.result`（预留） | 驾驶端到服务端 | `kind, deviceId, changedSeq, status, observedValue`。本版未接入，不发送。 |
| `train.claim` | 驾驶端到服务端 | `requestId, spawnId, seatCarIndex, formation, poseSeq, poses, speedMps`。首次确认司机位后请求。 |
| `train.release` | 驾驶端到服务端 | `requestId, trainId, reason`。客户端只允许 `despawn`、`world_change`，服务器内部还有 `timeout`、`room_closed`。 |
| `player.frame` / `train.frame` | 驾驶端到服务端再到同房间客户端 | 可合并的实时位置帧，分别有 `frameSeq` 和 `poseSeq`。服务器加来源、代次和时间，禁止透传用户提供的身份。 |

首轮编组只允许四节 `42201..42204` 或八节 `40601..40608`，均仅尾节反装，按 `FrontToBack`，不接收自定义涂装字段。下表之后的通用车型和调度规则为目标设计，以实际消息校验器为准。`Ctrl+Shift+U` 是玩家对自己生成车辆的本地确认；首版不能从 TSW 独立证明生成来源，切勿用于 AI。司机端只对一列附近 BR406 启用可选三维显示，BR422 仅同步数据。暂不插值。

调度请求和已提交事件示例，`expectedSeq=12` 是该道岔的上次变更，不要求整个房间停留在 12：

```json
{"v":1,"type":"device.set","roomId":"8","requestId":"a0e89a46-75b5-409f-81d7-358d6eaca2fd","kind":"junction","deviceId":42,"expectedSeq":"12","value":"branch"}
```

```json
{"v":1,"type":"room.event","roomId":"8","roomSeq":"27","eventType":"device.changed","payload":{"kind":"junction","deviceId":42,"expectedSeq":"12","value":"branch"}}
```

## 初始与增量

1. 玩家在场景步行时加入。服务端验证用户、房间及预共享版本，调用 `join_room`。客户端不能发送采集 JSONL 当作权威线路。版本不匹配时拒绝，缺本机 DLC 可降级为无模型标记，不能由其他玩家提供资源。
2. 单进程把加入、读取和可靠命令串行执行。调用 `read_room_snapshot` 取得一致的 `baseSeq` 和全量设备、活动列车。每个设备含 `kind, deviceId, value, changedSeq`；`null` 表示未知。列车含 `trainId, ownerUserId, seatCarIndex, formation, claimedSeq, poseEpoch, poseSeq, poseAt, poses, speedMps`，本人的列车另带 `spawnId`。合并最新有效内存帧，数据库只作低频恢复点。在线玩家坐标另由内存发送。
3. 客户端原子替换后，从 `baseSeq+1` 顺序应用增量。序号小于等于已应用值则丢弃；跳号先暂停后续可靠事件并重新快照。断线后重新登录并获取全量。提交后广播中断可从数据库恢复，不能把尚未提交的变更发给客户端。
4. 设备目标只接受发布包中允许的值，不接受 `toggle`。自动重试只用原 `requestId` 和原始参数。`STALE_DEVICE` 先同步再由调度员决定，不能替换期望序号后自动重试。设备未加载时缓存最新目标，重新加载后先读再执行、回读确认。回读不符上报，不能宣布进路已锁闭。

## 认领与清理

- 客户端给每个本机新生成的原生编组分配不重复的 `spawnId`，在同一世界重连时保留。首次进入 `SeatRole=Engineer` 且确认属于自己的原生车辆才申请，不能认领乘客座、AI、别人的代理或仅凭距离推断的列车。如何可靠区分游戏菜单生成与场景原有车辆仍需实测；无法确认则不自动认领。服务器可验证成员身份、消息和重复占用，但无法仅靠一个 UUID 证明游戏端的生成来源。
- 认领成功由服务器产生 `trainId` 和完整 `train.claimed` 事件。以 `FrontToBack` 顺序传 1 至 32 节 `formation`，每项只有 `vehicleId, reverse` 和可选 `liveryId`，引用本房间车型库。同一房间每用户最多有一列活动车。离席步行、换端、原车视图暂时未加载都不释放。首版不支持在已认领期间增删编组成员或转让车主。
- 清理必须针对确切的 `trainId`。确认原车移除或换世界后，服务器提交 `train.released`，所有接收端只清理该 ID 的代理，之后才可认领新车。成功回执丢失时重放不会重复建车。旧 `spawnId` 不复用，新生成同车型也使用新 ID。迟到的旧车帧不得复活已删实体。
- 建议每 5 秒心跳、15 秒无心跳标记失联，保留绑定 30 秒等待重连。重连匹配同一原车才恢复上报，否则等待确认或超时释放。超时任务携带原代次和原 `trainId`，重连后旧任务失效。在线表、超时和重新绑定属于后续服务端逻辑，不由 MySQL 自行定时执行。

## 高频帧

`player.frame` 含 `frameSeq, activity, xCm, yCm, zCm, yawDeg, speedMps`，驾驶时附 `cabTrainId`；步行时不附。`train.frame` 含 `trainId, poseSeq, poses, speedMps`，每节位姿依次为 `[xCm,yCm,zCm,yawDeg,pitchDeg,rollDeg]`，使用 TSW 远空间厘米与角度，速度单位米每秒。姿态数组顺序与编组一致，所有数值必须有限。首轮建议 10 Hz，接收端单独插值，服务器每 5 秒按房间批量保存快照。

```json
{"v":1,"type":"train.frame","roomId":"8","trainId":"900","poseSeq":"73","poses":[[2200,10,0,0,0,0],[-300,10,0,180,0,0]],"speedMps":0}
```

实时帧不占用 `roomSeq`；按玩家或列车及对应的 `(epoch, frameSeq)`、`(poseEpoch, poseSeq)` 数值比较，仅接受更新帧。服务器核对来源连接仍有效、上报者是当前车主、车节数和变化范围合理。未收到认领事件时不按帧建车。拥塞时只保留每实体最新帧，可靠事件不能静默丢失。车门、运行计划、联锁和占用另行设计。