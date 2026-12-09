# 第十二周：业务服务扩容与共享数据验证

## 1. 扩容方案

### 扩容对象与职责

选择个人校园二手教材系统中的 textbook-service 作为扩容对象。

该服务负责发布教材、按 ID 查询教材及查询教材列表，
业务数据通过 Spring Data JPA 持久化到 MySQL。
本次将应用实例数由 1 扩容至 2，再恢复为 1，
数据库沿用现有设计。

订单服务、用户服务、网关和数据库保持各自原有职责。
创建教材时仍由教材服务调用用户服务校验卖家是否有效。

### 请求入口与验证接口

所有业务读写通过已有网关完成，请求入口为：

http://localhost:8080

| 用途 | 接口 | 预期结果 |
|---|---|---|
| 登录获取 Token | POST /api/auth/login | HTTP 200 |
| 创建教材 | POST /api/textbooks | HTTP 201，返回教材 ID |
| 查询指定教材 | GET /api/textbooks/{id} | HTTP 200，返回该教材 |
| 查询教材列表 | GET /api/textbooks?keyword=关键字 | HTTP 200 |

教材接口携带有效的 USER 或 ADMIN Bearer Token。

创建教材需要有效的 sellerId。
若需要新建卖家资料，由管理员通过 POST /api/users 创建，
该资料 ID 与登录账号名称是不同概念。

### 数据位置与服务对应关系

| 组件 | 配置及作用 |
|---|---|
| Gateway | 对外端口 8080，统一接收业务请求并进行鉴权 |
| 网关路由 | textbook-route，匹配 /api/textbooks 和 /api/textbooks/** |
| 路由目标 | lb://textbook-service |
| Nacos | 服务发现地址 nacos:8848 |
| 服务发现 Group | CAMPUS_TEXTBOOK_GROUP |
| 教材实例 A | textbook-service 原有应用实例，容器内端口 8080 |
| 教材实例 B | textbook-service 扩容新增实例，容器内端口 8080 |
| 数据库容器 | textbook-db |
| 数据库 | campus_textbook |
| 业务表 | textbooks |
| 数据持久化卷 | textbook_mysql_data |

请求与数据访问关系：

```text
客户端
  │ 携带 Token
  ▼
Gateway :8080
  │ 根据 Nacos 发现 textbook-service 实例
  ├────────► 教材实例 A ──────┐
  └────────► 教材实例 B ──────┤
                             ▼
                      textbook-db:3306
                      campus_textbook
                         textbooks
                             │
                             ▼
                     textbook_mysql_data
```

两个应用实例使用不同的容器 IP，因此可以使用相同的容器内端口。
教材服务不单独向宿主机发布业务端口，统一通过网关访问。

### 三个阶段的部署方式

使用项目根目录现有 compose.yaml，通过 --scale 调整应用实例数。
执行前，网关、Nacos、数据库和用户服务等依赖应已正常运行。

| 阶段 | textbook-service 运行实例数 | textbook-db 实例数 | 验证重点 |
|---|---:|---:|---|
| 单实例基线 | 1 | 1 | 新建教材 A，记录 ID 和关键字段 |
| 扩容后 | 2 | 1 | 两个实例均就绪并注册，可读取同一教材 A |
| 恢复单实例 | 1 | 1 | 缩容后继续查询教材 A，并验证业务读写 |

部署命令如下。

单实例基线：

```bash
docker compose up -d --no-deps --scale textbook-service=1 textbook-service
```

扩容到双实例：

```bash
docker compose up -d --no-deps --scale textbook-service=2 textbook-service
```

恢复单实例：

```bash
docker compose up -d --no-deps --scale textbook-service=1 textbook-service
```

每次调整后均检查：

```bash
docker compose ps textbook-service
```

结合 Nacos 中的健康实例和各实例的实际请求处理证据判断就绪情况，
不将 Compose 命令返回成功直接视为服务已经可以使用。

### 双实例期间的停止验证

在双实例均健康后，记录原实例 A 和新增实例 B 的容器 ID、
容器 IP及 Nacos 注册信息，再停止原实例 A。

此时实际运行的教材服务实例数为 1。
等待服务发现刷新后，通过网关：

1. 查询单实例阶段创建的教材 A，核对相同 ID 和关键字段。
2. 创建新的教材 B，证明新增实例仍能完成写入。
3. 按教材 B 的 ID 查询，核对写入结果。

停止原实例和最终缩容是两个独立验证步骤。
完成停止验证后先恢复双实例并等待就绪，
再执行恢复单实例命令。

Compose 缩容时不预设一定保留哪个实例。
记录实际存活实例，并继续通过网关核对业务数据。

### 同一份业务数据的验证约定

每次实验使用唯一的 ISBN 和教材标题，避免与历史数据冲突。

单实例阶段创建教材 A 后，记录以下关键字段：

- id
- title
- isbn
- sellerId
- price
- stock

双实例阶段、停止原实例后、最终缩容后，
均使用同一个教材 A 的 ID 查询并核对这些字段，
不使用另一条教材记录代替。

停止原实例后新建的教材 B 也记录 ID 和关键字段，
并在最终缩容后再次查询，验证故障期间写入的数据仍可使用。

本次实验不对这些测试教材下单，避免其他业务扣减库存，
影响库存字段的一致性核对。

### 请求实际由哪些实例处理

结合以下三类信息建立对应关系：

1. Compose：记录容器 ID、容器 IP、健康状态和运行实例数。
2. Nacos：确认同一服务名下的健康实例及其 IP、端口。
3. 业务请求：通过实例日志或业务响应中的实例标识，
   确认请求实际落到了哪个教材服务实例。

现有 /api/textbooks/stock-warning 接口返回 HOSTNAME 实例标识，
可以辅助观察网关是否访问了不同实例。

但该接口本身不能证明同一教材记录分别由两个实例读取。
后续实现将在教材读写接口日志或响应头中提供实例标识，
将业务数据 ID 与实际处理实例关联。

连续请求并等待就绪后，应能观察到两个实例处理请求。
不要求请求严格交替，也不以请求数量完全相等作为通过条件。

### 为什么需要共享数据库

两个实例是同一个教材服务的不同运行副本，
应对外提供同一份业务数据。

实例 A 创建教材后，实例 B 必须能够读取同一条记录。
如果每个实例使用独立且不共享的数据库，
网关转发到不同实例时可能出现查询不到教材或数据不一致。

本次两个实例均连接：

jdbc:mysql://textbook-db:3306/campus_textbook

业务数据由数据库及其持久化卷保存，
应用实例停止或删除不应删除已提交的教材记录。

### 数据库连接数变化

每个应用实例都有独立的 Hikari 数据库连接池。

若每个实例的 maximumPoolSize 为 P，
单实例的连接池上限为 P，
双实例的连接池上限合计可能达到 2P。

例如每实例最大连接数为 8 时，
教材服务的连接池上限合计可能由 8 增加到 16。
具体数值以当前环境实际生效的 Nacos 配置为准。

实际连接数由业务并发、最小空闲连接数及连接池状态决定，
不一定立即翻倍。
还需考虑其他应用连接和 MySQL 的 max_connections 容量。

### 等待、重试与适用条件

实例启动、Nacos 注册、健康状态变化和网关发现刷新均需要时间。
实验将记录等待和重试过程，以实例就绪后的业务结果为准，
不要求切换期间零中断。

该方案适用于应用实例不依赖本地内存保存关键业务状态、
业务数据已持久化且数据库容量足够的场景。

增加应用实例能够分担应用层请求，
但共享数据库仍可能成为容量瓶颈或单点故障。
本次不验证数据库复制、分片或数据库高可用，
也不以扩容数量推断吞吐量必然成倍提升。

## 2. 多实例配置

### 配置文件与关键配置

本次沿用项目现有配置：

| 文件 | 用途 |
|---|---|
| compose.yaml | 应用编排、数据库连接、健康检查及网络 |
| services/textbook-service/src/main/resources/application.yml | 服务名称、Nacos 注册及数据库持久化 |
| services/gateway-service/src/main/resources/application.yml | 基于服务发现的网关路由 |

现有 Compose 配置没有为教材服务指定固定 container_name，
也没有为每个教材实例绑定相同的宿主机端口。

两个实例各自使用容器内的 8080 端口，
通过不同容器 IP 区分，不产生端口冲突。

教材服务统一配置为：

```yaml
SERVER_PORT: "8080"
NACOS_SERVER_ADDR: nacos:8848
NACOS_GROUP: CAMPUS_TEXTBOOK_GROUP
```

Spring 应用名称为 textbook-service。
未固定服务发现实例 ID，也未将两个实例的注册地址写成同一个 IP。

两个实例使用同一数据库地址：

```text
jdbc:mysql://textbook-db:3306/campus_textbook
```

数据库账号为 textbook_app，密码通过本地环境变量注入。
业务数据由 JPA 持久化到 textbooks 表，
数据库文件保存在 textbook_mysql_data 数据卷中。

网关继续使用服务发现路由：

```yaml
- id: textbook-route
  uri: lb://textbook-service
  predicates:
    - Path=/api/textbooks,/api/textbooks/**
```

网关没有固定到某个教材实例的容器地址。

### 扩容命令

依赖服务正常运行后，在项目根目录执行：

```bash
docker compose config --quiet

docker compose up -d --no-deps \
  --scale textbook-service=2 textbook-service

docker compose ps textbook-service
```

扩容后等待新实例启动、健康检查通过并完成 Nacos 注册，
再核对两个实例的实际状态。

### 实际启动结果

| 实例 | 容器标识 | 地址 | 容器健康状态 | Nacos状态 |
|---|---|---|---|---|
| textbook-service-1 | 169dd590aab8 | 172.20.0.10:8080 | healthy | healthy |
| textbook-service-2 | b92f6af08e2f | 172.20.0.9:8080 | healthy | healthy |

两个实例在 Nacos 中使用相同服务名 textbook-service，
同属 CAMPUS_TEXTBOOK_GROUP，
能够通过不同 IP 和容器标识区分。

两个实例的 /actuator/health 均返回 UP。

本次同时查询 MySQL 连接列表，确认来自
172.20.0.5 和 172.20.0.12 的连接均访问 campus_textbook，
证明两个应用实例已经连接到同一业务数据库。
连接数是查询时的瞬时值，不作为固定配置值。

以上地址和容器标识为本次实际运行结果，
容器重建后可能发生变化。

### 验证结论

现有配置支持教材服务双实例运行，
不存在固定容器名称、重复宿主机端口绑定或重复注册地址造成的扩容冲突。

两个实例已健康注册并连接同一业务数据库，
网关保持基于 Nacos 服务发现的转发配置。

同一业务记录跨实例读取、停止原实例后的读写、
以及最终缩容后的数据验证，将在下一部分完成。

## 3. 扩容验证

### 实现思路与实例识别

教材创建和按 ID 查询接口增加 X-Textbook-Instance 响应头，
值为处理请求的容器 HOSTNAME。

接口同时记录 SCALING_REQUEST 日志，包含实例标识、
请求方法、教材 ID 和本次实验编号。

scripts/scaling-test.sh 使用相同网关地址完成全部业务请求。
脚本将处理实例与 Compose 容器标识核对，
不以容器数量或 Nacos 注册数量代替业务转发证据。

### 脚本使用方式

脚本依赖 Bash、Python 3 和 Docker Compose，
在 Git Bash 中按顺序运行：

```bash
bash scripts/scaling-test.sh baseline
bash scripts/scaling-test.sh dual
bash scripts/scaling-test.sh stopped
bash scripts/scaling-test.sh restored
bash scripts/scaling-test.sh final
```

各阶段的扩缩容和启停命令手动执行。
脚本不清空业务数据，不自动停止或删除容器。

实验状态保存在 work/scaling-test/state.json，
仅保存实验编号、容器 ID、业务记录和关键字段。
密码通过隐藏输入读取，Token 不写入文件。

查看公共实验信息：

```bash
bash scripts/scaling-test.sh info
```

等待上限通过 SCALING_WAIT_SECONDS 设置，默认180秒，
允许设置为1至600秒。本次建议使用300秒。

读取时遇到发现刷新期间的连接失败或部分5xx响应，
会在等待上限内重试并输出 WAIT 信息。
记录字段不一致、实例错误或阶段条件不符时返回非零退出码。
写入失败不自动重试，避免不明确的提交结果造成重复创建。

### 实际执行命令

```bash
export SCALING_WAIT_SECONDS=300

docker compose build textbook-service

docker compose up -d --no-deps --scale textbook-service=1 textbook-service
bash scripts/scaling-test.sh baseline

original=$(python -c 'import json; print(json.load(open("work/scaling-test/state.json"))["originalId"])')

docker compose up -d --no-deps --scale textbook-service=2 textbook-service
bash scripts/scaling-test.sh dual

docker stop "$original"
bash scripts/scaling-test.sh stopped

docker start "$original"
bash scripts/scaling-test.sh restored

docker compose up -d --no-deps --scale textbook-service=1 textbook-service
bash scripts/scaling-test.sh final
echo "final exit code: $?"
```

### 实际数据与验证结果

实验编号：

```text
b8d733e2-4369-4e69-a9e7-7d49e2e51cf8
```

原容器完整 ID：

```text
67c1cc5bfb7773f9df8b2a2e4fec8425691d9edb85ca79bc38d8871ee8c025c9
```

| 实例 | HOSTNAME |
|---|---|
| 原实例 | 67c1cc5bfb77 |
| 扩容新增实例 | eccf360a73e8 |

| 字段 | 教材 A | 教材 B |
|---|---|---|
| id | 11 | 12 |
| title | Scaling A b8d733e243694e69a9e7 | Scaling B b8d733e243694e69a9e7 |
| isbn | s12-A-b8d733e243694e69a9e7 | s12-B-b8d733e243694e69a9e7 |
| price | 19.90 | 19.90 |
| stock | 7 | 7 |
| sellerId | 17 | 17 |

所有业务请求均通过 http://localhost:8080 网关完成。

| 阶段 | 实际结果 |
|---|---|
| 单实例基线 | 原实例创建并读回 A=11，保存原容器 ID |
| 双实例运行 | 两个不同实例分别读取 A=11，关键字段一致 |
| 停止原实例 | 剩余实例读取 A=11，创建并读回 B=12 |
| 恢复原实例 | 原容器恢复，两个实例重新读取 A，原实例也能读取 B |
| 缩容为单实例 | 保留实例继续读取 A=11、B=12，关键字段一致 |

最终输出 ALL SCALING TESTS PASSED，final 退出码为0。
实验结束后，textbook-service 保持一个健康实例。

### 实例关联证据

通过响应头 X-Textbook-Instance 识别处理业务请求的实例，
并与 Compose 容器 HOSTNAME 核对。

已保存的实例日志包含以下关联信息：

```text
SCALING_REQUEST instance=67c1cc5bfb77 method=GET textbookId=11 run=b8d733e2-4369-4e69-a9e7-7d49e2e51cf8
SCALING_REQUEST instance=eccf360a73e8 method=GET textbookId=11 run=b8d733e2-4369-4e69-a9e7-7d49e2e51cf8
SCALING_REQUEST instance=eccf360a73e8 method=POST textbookId=12 run=b8d733e2-4369-4e69-a9e7-7d49e2e51cf8
```

同一实验编号和教材 ID 贯穿验证，
证明两个实例处理的是同一条业务记录。

## 4. 复盘说明

### 新增实例读取扩容前数据的证据

单实例阶段由原实例 67c1cc5bfb77 创建教材 A，记录 ID 为11。

扩容后，通过同一个网关查询同一条 A=11，
响应中的实例标识分别为 67c1cc5bfb77 和 eccf360a73e8，
两个实例返回的标题、ISBN、价格19.90、库存7及卖家ID17一致。

响应头与 SCALING_REQUEST 日志均关联同一个教材ID和实验编号，
证明新增实例能够读取扩容前已持久化的数据。

停止原实例后，剩余实例创建了 B=12；
恢复原实例后，原实例也能读取 B，进一步验证了业务数据共享。

### 停止一个实例后仍可服务的原因与条件

两个教材实例提供相同接口，连接同一个 campus_textbook 数据库，
关键业务记录不依赖某个应用容器的内存或本地文件保存。

停止原实例后，剩余健康实例通过网关继续读取 A，
并成功创建和读回 B。最终缩容为单实例后，
A=11和B=12的ID与关键字段仍保持一致。

继续服务需要满足以下条件：

- 剩余教材实例已启动并通过健康检查。
- Nacos 中有可用实例，网关能够获得更新后的实例列表。
- 数据库正常，网络、数据库凭据和连接池配置有效。
- 创建教材依赖的用户服务可用，卖家资料有效。
- 登录认证服务可用，请求携带有效Token。

网关健康接口返回成功不代表所有下游服务均已就绪。
实例注册和发现刷新需要时间，本次以等待后的业务结果为准，
不宣称切换期间零中断。

### 数据库瓶颈与不可用的局限

仅增加应用实例不能解决数据库瓶颈或数据库不可用问题。

数据库较慢时，增加应用实例可能带来更多数据库连接和并发请求，
反而增加数据库压力。应结合慢SQL、索引、连接池和数据库容量分析处理。

数据库不可用时，两个应用实例都无法完成依赖数据库的业务读写。
本次数据库仍是共享依赖，未验证数据库高可用、复制或分片，
也不能根据应用实例增加就推断吞吐量必然成倍提升。

### 本次问题与处理

本次将 Compose 项目名从 campus-textbook-week06
调整为不含课程周次的 campus-textbook。

Compose 项目名变化会影响默认数据卷名称。
迁移时通过本机 compose.override.yaml 显式绑定原有数据卷，
并核对三个业务数据库迁移前后的数据指纹一致，
避免因使用新空卷而误认为历史业务数据丢失。

另外，Docker恢复后曾出现网关已就绪、用户服务仍在启动的情况，
登录请求出现连接中断。等待依赖服务健康后继续验证，
并为脚本登录阶段增加有上限的临时连接错误重试；
401仍立即失败，业务创建请求不自动重发。

### 最终结论

本次通过同一网关完成了单实例、双实例、
停止原实例、恢复及缩容验证。

两个实例能够访问同一份持久化业务数据，
停止一个实例后剩余实例仍可完成读写，
缩容后两条实验记录的ID与关键字段保持一致。

脚本最终输出 ALL SCALING TESTS PASSED，退出码为0。
结论适用于本次实验条件，不代表数据库高可用或零中断保障。
