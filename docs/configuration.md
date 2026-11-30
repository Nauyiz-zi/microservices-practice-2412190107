# Nacos Config 配置说明

## 环境设计

用户服务和教材服务使用三类配置环境：

| 环境 | 用途 | 配置来源 |
|---|---|---|
| dev | 本地开发演示 | Nacos 开发配置 |
| test | 测试演示 | Nacos 测试配置 |
| unit | Maven 自动测试 | src/test/resources/application-unit.yml，使用 H2 |

运行环境通过 APP_PROFILE 选择，由 Compose 传入
SPRING_PROFILES_ACTIVE，默认 dev。

本方案顺序切换同一套业务容器，不同时启动两套 dev/test 服务。
dev/test 演示沿用现有业务数据库，只验证配置环境隔离；
unit 自动测试使用 H2，不依赖真实数据库和 Nacos。

## Data ID、Group 和用途

所有远程配置均位于 public 命名空间，namespace ID 留空。

| 环境 | Data ID | Group | 用途 |
|---|---|---|---|
| dev | user-service-dev.yaml | CAMPUS_TEXTBOOK_CONFIG | 用户服务开发参数，最大连接数7、最小空闲2 |
| dev | textbook-service-dev.yaml | CAMPUS_TEXTBOOK_CONFIG | 教材服务开发参数，最大连接数8、最小空闲2 |
| test | user-service-test.yaml | CAMPUS_TEXTBOOK_CONFIG_TEST | 用户服务演示测试参数，最大连接数3、最小空闲2 |
| test | textbook-service-test.yaml | CAMPUS_TEXTBOOK_CONFIG_TEST | 教材服务演示测试参数，最大连接数4、最小空闲2 |
| dev | textbook-business-dev.yaml | CAMPUS_TEXTBOOK_CONFIG | 教材库存预警阈值与业务配置版本，支持动态刷新 |
| test | textbook-business-test.yaml | CAMPUS_TEXTBOOK_CONFIG_TEST | 测试演示环境库存预警阈值与业务配置版本，支持动态刷新 |

开发配置示例保存在 config/nacos/dev/，
测试配置示例保存在 config/nacos/test/。
文件必须发布到 Nacos，服务才能读取。

配置内容包含非敏感连接池参数、日志级别和验证标记。
开发标记分别为 nacos-user-dev-v1、nacos-textbook-dev-v1；
测试标记分别为 nacos-user-test-v1、nacos-textbook-test-v1。

## 配置加载与隔离

application-dev.yml 和 application-test.yml 分别通过
spring.config.import 显式导入各自的 Data ID 与 Group。

环境由本地部署参数决定，远程配置不设置 spring.profiles.active，
防止配置内容反过来改变环境选择。

自动测试类使用 @ActiveProfiles("unit")。
application-unit.yml 关闭 Nacos Config 和服务发现，使用 H2。
用户服务在 unit 下使用测试生成的临时 JWT 密钥；
dev/test 部署使用本地只读挂载的密钥。

连接池配置使用 refreshEnabled=false，修改后需要重启相关服务。

教材业务配置 textbook-business-dev.yaml、
textbook-business-test.yaml 使用 refreshEnabled=true。
StockWarningPolicy 使用 @RefreshScope，在配置变化后刷新业务参数，
无需重新打包或重启服务。

切换dev/test运行环境仍需重新创建相应容器，
不属于同一运行环境内的动态刷新。

## 安全边界

.env、数据库密码、账号密码哈希和 JWT 私钥不提交到 Git。
远程示例只保存非敏感配置。

配置 Group 与服务发现 Group 分开管理。
现有服务发现 Group 保持 CAMPUS_TEXTBOOK_GROUP，
不能将其误填为配置 Group。

配置读取接口经过现有网关鉴权，仅返回固定的非敏感字段，
不开放任意环境变量、数据库连接地址或密钥查询。

## 验证方法

通过已有 scripts/config-test.sh 验证配置值和实际 Hikari 参数一致。

dev 环境：

```bash
bash scripts/config-test.sh
echo "config-test exit code: $?"
```

test 环境：

```bash
CONFIG_PROFILE=test \
EXPECTED_USER_POOL=3 \
EXPECTED_TEXTBOOK_POOL=4 \
EXPECTED_USER_MARKER=nacos-user-test-v1 \
EXPECTED_TEXTBOOK_MARKER=nacos-textbook-test-v1 \
bash scripts/config-test.sh

echo "config-test exit code: $?"
```

成功时输出 ALL CONFIG READ CHECKS PASSED，退出码为0；
环境、标记、配置值或实际连接池值不匹配时返回1。

Maven 自动测试：

```bash
mvn -f services/user-service/pom.xml test
mvn -f services/textbook-service/pom.xml test
```

## 动态配置验证

动态参数为 campus.business.stock-warning-threshold，
配置版本为 campus.business.revision。
示例文件分别位于：

- config/nacos/dev/textbook-business-dev.yaml
- config/nacos/test/textbook-business-test.yaml

两份配置均发布到public命名空间，Group见前面的Data ID表格。

验证接口为：

GET /api/textbooks/stock-warning?stock=5

接口通过既有网关鉴权，返回库存、阈值、预警判断、
配置版本及实例和JVM身份信息。

### 操作步骤

1. 将开发业务配置设置为阈值3、版本v1并发布，等待同步。
2. 在Git Bash运行：

```bash
CONFIG_MODE=dynamic CONFIG_PROFILE=dev bash scripts/config-test.sh
echo "config-test exit code: $?"
```

3. 脚本采集基线后，在Nacos编辑textbook-business-dev.yaml，
   将阈值改为10、版本改为v2并发布。
4. 期间不重新打包、不重启或重建服务，等待脚本检测更新。

### 实际验证结果

本次已在dev环境完成验证：

| 项目 | 修改前 | 修改后 |
|---|---|---|
| 固定库存 | 5 | 5 |
| 预警阈值 | 3 | 10 |
| 配置版本 | v1 | v2 |
| 预警判断 | false | true |
| instance、pid、startedAt | 基线值 | 与基线一致 |

脚本输出SAME_JVM及ALL DYNAMIC CONFIG CHECKS PASSED，
退出码为0，证明配置在同一JVM中动态生效。

test环境已提供对应业务配置与刷新导入；
本次动态变更的实际验证记录针对dev环境。

重复验证前，先恢复阈值3、版本v1并等待同步。
