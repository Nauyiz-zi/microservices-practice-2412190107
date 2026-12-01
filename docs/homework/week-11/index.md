# 第十一周：RabbitMQ领域事件与异步解耦

## 1. 设计领域事件

### 实现思路

选择“订单创建成功后生成买家站内通知”作为异步处理场景。

订单服务order-service产生OrderCreated事件，
用户服务user-service消费事件并保存站内通知。
订单创建不等待通知处理完成，降低服务之间的同步依赖。

库存扣减继续沿用原有流程，
OrderCreated事件只触发通知，不再次扣减库存，
也不表示订单已经付款。

### 事件与路由设计

| 项目 | 设计 |
|---|---|
| 事件 | OrderCreated，schemaVersion=1 |
| 生产者 | order-service |
| 消费者 | user-service |
| Exchange | campus.textbook.order.events |
| Exchange类型 | topic |
| Queue | campus.textbook.user.order-created.notifications |
| Routing Key | order.created.v1 |
| 消费结果 | user-db中的订单创建通知记录 |

完整JSON示例、字段说明、失败队列及可靠性设计见[领域事件设计](../../messaging.md)。

通过事务Outbox记录待发送事件，
使用发送确认、消费确认、eventId唯一约束及死信处理，
应对发布失败、重复投递和消费失败。

以上机制已完成实现，部署及真实消息收发结果见第2至第4部分。

### 检查命令

在项目根目录PowerShell中检查文档：

```powershell
Test-Path .\docs\messaging.md

Select-String -Path .\docs\messaging.md `
  -Pattern "OrderCreated|order-service|user-service|Exchange|Queue|Routing Key|eventId"
```

第一条命令应返回True，
第二条命令应能定位事件、参与服务、路由及消息示例。

这些命令只检查设计文档内容，不代表消息流程运行成功。

### 设计结果与关键结论

已完成适合异步处理的场景选择，
明确生产者、消费者、Exchange、Queue、Routing Key，
并提供带版本与唯一事件编号的JSON消息协议。

订单和通知职责分离，通知延迟不阻塞订单创建。
消费者以eventId去重，避免重复投递造成重复通知。
已完成RabbitMQ集成及真实发送、消费验证，证据见后续部分。

## 2. 集成 RabbitMQ

### 实现思路

Compose新增rabbitmq:4.3.6-management，
使用持久化数据卷和独立业务vhost /campus-textbook。
真实连接密码保存在本地.env，模板仅提供占位符。

order-service在保存订单的同一本地事务中写入Outbox。
后台任务发布OrderCreated事件，使用持久化消息、
Publisher Confirms及mandatory返回检查。
确认成功后标记已发送，失败保留事件并退避重试。

user-service监听订单创建通知队列，
提交通知事务后由容器确认消息。
通知eventId主键用于去重，orderId同时具有唯一约束。

消费临时失败最多尝试3次，失败后进入死信队列；
非法消息直接拒绝，记录MQ_REJECT日志。

新增管理员通知查询接口，核验消息消费后的实际落库结果。

### 运行命令

```powershell
docker compose config --quiet
mvn -f .\services\user-service\pom.xml test
mvn -f .\services\order-service\pom.xml test
docker compose build user-service order-service
docker compose up -d rabbitmq
```

RabbitMQ healthy后，先启动一个用户实例完成新表初始化，
再扩为两个实例并重建订单服务。

服务全部healthy后触发新订单：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\gateway-auth-smoke.ps1
```

查询生产与消费日志：

```powershell
docker compose logs --no-color --since=10m order-service user-service |
    Select-String -Pattern "MQ_PUBLISHED|MQ_CONSUMED|MQ_DUPLICATE|MQ_RETRY|MQ_REJECT|MQ_DEAD_LETTER"
```

使用ADMIN Token查询：
GET /api/auth/order-notifications?orderId=本次订单ID。

另外通过管理页面发布非法事件，
检查MQ_REJECT日志和死信队列。

### 验证结果

已完成RabbitMQ正常消息收发及非法消息处理验证。

| 验证项 | 实际结果 |
|---|---|
| 正常事件发布 | order-service输出MQ_PUBLISHED，orderId=22 |
| 正常事件消费 | user-service输出MQ_CONSUMED，orderId=22 |
| 事件关联 | 生产日志、消费日志及通知记录的eventId一致 |
| 通知落库 | 订单22生成一条通知，buyerId=14 |
| 非法消息处理 | 消费者输出MQ_REJECT |
| 死信队列 | 再次发布非法消息后，Ready数量由3增加到4 |
| 通知数量 | 发布非法消息前后均为1，没有新增通知 |
| 主队列最终状态 | Ready=0，Unacknowledged=0 |

本次正常事件的eventId为：
e6a96a64-598b-4dc8-a254-410cb21e3d3b。

非法消息测试内容为：

```json
{"eventType":"BadEvent","schemaVersion":99}
```

测试期间未创建新订单。
发布非法消息前后分别查询order_notifications表，
通知总数均为1，同时死信队列增加一条消息。

### 关键结论
订单服务能够发布OrderCreated事件，
用户服务能够消费事件并保存站内通知。

非法消息被拒绝并进入死信队列，不生成业务通知。
通过关联事件编号、查询通知记录及比较死信数量，
验证了正常流程和错误处理。

## 3. 可观察证据

### 实现思路

通过RabbitMQ管理界面、服务关联日志和通知查询，
观察订单事件从发布到消费落库的处理过程。

管理界面用于观察队列及消费者状态；
服务日志通过相同eventId关联生产者与消费者；
通知查询用于核对消费后的业务记录。

队列消息数为0只表示当前没有积压，
必须结合消费日志和业务结果判断是否处理成功。

### 运行命令

RabbitMQ管理界面：

http://localhost:15672/

选择vhost /campus-textbook，
在Queues and Streams查看：

- campus.textbook.user.order-created.notifications
- campus.textbook.user.order-created.notifications.dlq

查询本次事件的关联日志：

```powershell
docker compose logs --no-color order-service user-service |
    Select-String -SimpleMatch "e6a96a64-598b-4dc8-a254-410cb21e3d3b"
```

异步通知查询接口：

GET /api/auth/order-notifications?orderId=22

该接口需要ADMIN Token。

### 验证结果

已提供RabbitMQ管理界面和消息发送、消费日志两类证据。

| 验证项 | 实际结果 |
|---|---|
| RabbitMQ版本 | 4.3.6 |
| Virtual host | /campus-textbook |
| 主队列状态 | running，Ready=0，Unacked=0 |
| 死信队列状态 | running，Ready=4，Unacked=0 |
| 生产者 | order-service输出MQ_PUBLISHED，orderId=22 |
| 消费者 | user-service-2输出MQ_CONSUMED，orderId=22 |
| 事件关联 | 两侧eventId一致 |

本次关联的eventId为：
e6a96a64-598b-4dc8-a254-410cb21e3d3b。

管理界面展示业务队列及死信队列的实际状态；
服务日志通过同一eventId和orderId，
证明订单事件已经发布并被用户服务消费。

主队列Ready=0表示截图时没有待投递消息，
结合MQ_CONSUMED日志核验正常消费。
死信队列中的4条消息来自前一步的非法事件测试。

### 关键结论

通过队列状态与关联日志共同观察消息流转，
能够定位事件对应的订单、生产者和消费者，
满足至少两类可观察证据的要求。

## 4. 测试

### 实现思路

提供 `scripts/message-test.sh`，通过网关调用真实业务接口，
验证创建订单后经 RabbitMQ 异步生成通知的完整流程。

脚本使用 Bash 和 Python 3，不需要直接连接数据库或提供 RabbitMQ 密码。
登录密码通过隐藏输入读取，日志不输出密码和 Token。

每次运行创建独立的卖家、买家、教材和订单，避免历史通知造成误判。
脚本会保留本次创建的测试数据，便于根据订单 ID 和事件 ID 查询日志。

### 验证内容

1. 检查网关健康状态，登录普通用户和管理员账号。
2. 创建初始库存为 3 的教材，再创建数量为 1 的订单。
3. 轮询管理员通知接口，等待异步通知出现。
4. 验证通知数量为 1，事件 ID 为有效 UUID，
   且订单 ID、买家 ID、教材标题与本次请求一致。
5. 使用相同 requestId 重试创建订单，确认返回原订单，
   并在后续连续查询中确认通知数量及事件 ID 保持一致。
6. 查询教材库存，确认库存为 2。

相同 requestId 的测试验证订单请求幂等，
不代表已经模拟 RabbitMQ 重复投递。

### 运行命令

在仓库根目录的 Git Bash 中执行：

```bash
bash -n scripts/message-test.sh
bash scripts/message-test.sh
echo "message-test exit code: $?"
```

按提示输入 demo-user 和 demo-admin 的本地密码。

可通过环境变量调整网关地址和异步等待时间：

```bash
BASE_URL=http://localhost:8080 \
MESSAGE_TEST_TIMEOUT=180 \
bash scripts/message-test.sh

echo "message-test exit code: $?"
```

### 结果判定

全部检查通过时输出：

```text
[PASS] ALL MESSAGE TESTS PASSED
message-test exit code: 0
```

HTTP 状态不符、通知超时、通知内容不匹配、重复通知、
订单重试返回不同订单或库存错误时，脚本以非零状态退出。

### 实际运行结果

执行以下命令验证完整异步流程：

```bash
bash scripts/message-test.sh
echo "message-test exit code: $?"
```

本次创建订单 ID 为 23，买家 ID 为 16，教材 ID 为 10。
脚本轮询确认异步通知成功生成，通知数量为 1，
且订单、买家及教材信息与本次请求一致。

使用相同 requestId 重试后返回原订单，
通知事件 ID 和数量保持不变，教材库存由 3 减至 2。

最终输出 ALL MESSAGE TESTS PASSED，退出码为 0。

## 验证截图

### RabbitMQ队列与可观察证据

![RabbitMQ主队列和死信队列](<screenshots/屏幕截图 2026-12-01 223300.png>)

![相同事件的发送与消费日志](<screenshots/屏幕截图 2026-12-01 223334.png>)

### 完整异步流程测试

![消息测试通过及退出码为零](<screenshots/屏幕截图 2026-12-01 231631.png>)
