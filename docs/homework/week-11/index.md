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
