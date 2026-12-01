# RabbitMQ 领域事件设计

## 1. 业务场景

校园二手教材系统在订单创建成功后，为买家生成一条站内通知，
提示订单已创建、当前等待付款。

通知生成适合异步处理：订单服务负责订单事实，
用户服务负责通知记录，两者通过RabbitMQ解耦。
通知处理延迟不阻塞创建订单接口。

原有用户校验、教材查询和库存扣减流程保持原有职责。
本事件不重复执行库存扣减，也不表示订单已经付款。

## 2. 事件定义

| 项目 | 设计 |
|---|---|
| 事件名称 | OrderCreated |
| 协议版本 | 1 |
| 事件含义 | 一个待付款订单已成功持久化 |
| 生产者服务 | order-service |
| 消费者服务 | user-service |
| 消费结果 | 在user-db保存一条买家的订单创建通知 |
| 订单状态 | PENDING_PAYMENT |
| 编码 | UTF-8 |
| Content-Type | application/json |

buyerId使用现有业务用户资料ID，
不将其直接等同于JWT中的登录账号名称。

## 3. Exchange、Queue和Routing Key

| 项目 | 名称或配置 |
|---|---|
| Exchange | campus.textbook.order.events |
| Exchange类型 | topic |
| Queue | campus.textbook.user.order-created.notifications |
| Routing Key | order.created.v1 |
| Binding Key | order.created.v1 |
| Exchange与Queue持久化 | durable=true |
| 消息持久化 | persistent |

绑定关系：

order-service
→ campus.textbook.order.events
→ order.created.v1
→ campus.textbook.user.order-created.notifications
→ user-service

两个user-service实例监听同一个队列，形成竞争消费，
每条消息由其中一个实例处理。

队列名体现“校园教材业务、用户服务、订单创建通知”的含义，
不使用无业务含义的test队列名。

### 失败处理拓扑

| 项目 | 名称或配置 |
|---|---|
| 死信Exchange | campus.textbook.order.dlx |
| 死信Exchange类型 | direct |
| 死信Queue | campus.textbook.user.order-created.notifications.dlq |
| 死信Routing Key | order.created.failed |

主队列配置对应的死信Exchange和死信Routing Key，
失败消息进入死信队列，便于检查和后续重放。

## 4. 消息JSON示例

以下为协议示例，编号为示例值：

```json
{
  "eventId": "c7bdd60c-d3b1-4a4b-b01c-a1d37e386a8e",
  "eventType": "OrderCreated",
  "schemaVersion": 1,
  "occurredAt": "2026-11-30T08:30:00Z",
  "producer": "order-service",
  "data": {
    "orderId": 21,
    "orderNo": "ORD72a1281a59fc4068baf73516a8a8897a",
    "requestId": "72a1281a-59fc-4068-baf7-3516a8a8897a",
    "buyerId": 12,
    "sellerId": 11,
    "textbookId": 8,
    "textbookTitle": "计算机组成原理",
    "quantity": 1,
    "totalAmount": "25.50",
    "currency": "CNY",
    "status": "PENDING_PAYMENT"
  }
}
```

### 字段约定

| 字段 | 用途 |
|---|---|
| eventId | 唯一事件编号，重发时保持不变，用于消费去重 |
| eventType | 事件类型，本版本固定为OrderCreated |
| schemaVersion | 消息结构版本，本版本为1 |
| occurredAt | 订单创建事件发生时间，使用UTC时间格式 |
| producer | 事件生产者 |
| orderId、orderNo | 定位业务订单 |
| requestId | 关联原下单请求与幂等重试 |
| buyerId | 通知接收方的业务用户资料ID |
| sellerId、textbookId、textbookTitle | 通知所需的订单摘要 |
| quantity | 购买数量 |
| totalAmount | 金额字符串，消费端按十进制金额处理 |
| currency | 币种，示例为CNY |
| status | 创建时的订单状态快照 |

事件内容表示发生时的业务事实，不能用其中的状态推断订单此刻仍未付款。

消息不包含密码、JWT、签名密钥、数据库凭据等敏感信息。
消费者根据公开JSON协议解析，不依赖生产者内部Java类名。

## 5. 生产与消费流程

当前实现流程如下：

1. 用户通过网关创建订单。
2. 订单服务完成现有业务校验和库存请求。
3. 在order-db的同一本地事务中保存订单和待发送事件记录。
4. 事务提交后，由发送任务读取待发送事件并发布到RabbitMQ。
5. 用户服务消费OrderCreated事件。
6. 在user-db事务中保存通知，通知记录的eventId主键同时承担消费去重职责。
7. 数据库事务提交成功后确认消息。

通知内容示例：

“订单已创建：计算机组成原理，数量1，金额25.50元，等待付款。”

通知处理失败不回滚已经创建的订单，
事件通过重试或人工处理最终完成通知生成。

## 6. 可靠性与幂等设计

### 生产端

采用事务Outbox，将订单与事件记录保存到同一本地事务中，
避免订单已提交但待发送事件未被记录。

发送时开启Publisher Confirms及mandatory返回处理，
同时检查Broker确认和不可路由返回。
确认成功且未返回的消息，才将Outbox记录标记为已发送。

发布失败或结果未知时保留事件记录，记录错误并重试；
重试沿用原eventId，不生成新的事件编号。

相同requestId的幂等下单重试不得新增另一份订单创建事件，
通过订单requestId唯一约束及Outbox的orderId唯一约束控制。

### 消费端

采用至少一次投递与业务幂等处理，不宣称端到端Exactly Once。

以eventId建立数据库唯一约束。
重复投递已处理事件时，不重复创建通知。

通知记录及其eventId主键在同一数据库事务中提交；
提交成功后再确认RabbitMQ消息。
若提交后确认丢失，重复投递由唯一约束识别。

临时处理失败最多尝试3次，含首次处理；
仍失败则拒绝且不重新入原队列，进入死信队列。
非法JSON或不支持的协议版本进入明确的失败处理流程。

消息日志记录eventId、orderId、处理结果和重试信息，
便于关联生产与消费；不记录认证凭据。

## 7. 验证方法

执行`scripts/message-test.sh`验证完整异步流程：

1. 通过网关准备唯一编号的业务测试数据并创建订单。
2. 核对订单创建成功。
3. 使用管理员Token轮询用户服务中的通知记录，核对订单ID、买家ID、教材标题和事件ID。
4. 使用相同requestId重试下单，确认返回原订单，通知数量及事件ID保持不变。
5. 查询教材库存，确认初始库存3在购买数量1后为2。

相同requestId重试验证订单请求幂等，不等同于RabbitMQ重复投递测试。
发送确认、消费日志及死信队列证据见[本周作业文档](homework/week-11/index.md)。

通知验证查询接口由管理员访问，
不能因为知道buyerId就获得其他用户的通知。

真实验证应同时证明消息发送与通知落库。
仅展示RabbitMQ队列存在或队列消息数为0，不作为完整流程通过依据。

每次测试使用唯一业务编号，脚本成功返回0，
任一断言失败或等待超时返回非0。

## 当前完成范围

已增加RabbitMQ编排、订单事件生产、用户通知消费和失败处理代码。

订单与Outbox在同一本地事务中保存；
后台任务收到Broker确认且消息未被退回后标记发送成功。
发送失败保留原事件并退避重试。

消费者成功提交通知事务后返回，由监听容器确认消息。
通知记录的eventId主键同时承担消费去重职责，
本实现不另建独立的消费去重表。

消费最多尝试3次，仍失败进入死信队列；
非法消息直接拒绝并记录错误日志。

实际部署、发送确认、消费日志和通知落库结果，
记录在第十一周作业文档中。
