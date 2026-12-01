package com.zjgsu.zy.messaging;

import org.springframework.amqp.core.*;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.*;

@Configuration
@ConditionalOnProperty(
        name = "messaging.enabled",
        havingValue = "true")
public class OrderMessagingTopology {
    public static final String EXCHANGE =
            "campus.textbook.order.events";
    public static final String QUEUE =
            "campus.textbook.user.order-created.notifications";
    public static final String KEY = "order.created.v1";

    public static final String DLX =
            "campus.textbook.order.dlx";
    public static final String DLQ = QUEUE + ".dlq";
    public static final String DEAD_KEY = "order.created.failed";

    @Bean
    Declarables orderEventTopology() {
        var exchange = new TopicExchange(EXCHANGE, true, false);
        var deadExchange = new DirectExchange(DLX, true, false);

        var queue = QueueBuilder.durable(QUEUE)
                .deadLetterExchange(DLX)
                .deadLetterRoutingKey(DEAD_KEY)
                .build();

        var deadQueue = QueueBuilder.durable(DLQ).build();

        return new Declarables(
                exchange, deadExchange, queue, deadQueue,
                BindingBuilder.bind(queue).to(exchange).with(KEY),
                BindingBuilder.bind(deadQueue)
                        .to(deadExchange).with(DEAD_KEY));
    }
}