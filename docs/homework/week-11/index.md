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

完整JSON示例、字段说明、失败队列及可靠性设计见docs/messaging.md。

计划通过事务Outbox记录待发送事件，
使用发送确认、消费确认、eventId唯一约束及死信处理，
应对发布失败、重复投递和消费失败。

以上可靠性机制为后续实现方案，
本步骤尚未部署RabbitMQ或执行真实消息收发。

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
后续步骤将实现RabbitMQ集成及真实发送、消费验证。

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
