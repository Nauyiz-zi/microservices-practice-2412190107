package com.zjgsu.zy.messaging;

import org.slf4j.*;
import org.springframework.amqp.AmqpRejectAndDontRequeueException;
import org.springframework.amqp.core.Message;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.stereotype.Component;
import tools.jackson.databind.ObjectMapper;

@Component
@ConditionalOnProperty(
        name = "messaging.enabled",
        havingValue = "true")
public class OrderCreatedConsumer {
    private static final Logger log =
            LoggerFactory.getLogger(OrderCreatedConsumer.class);

    private final ObjectMapper json;
    private final OrderNotificationWriter writer;

    public OrderCreatedConsumer(
            ObjectMapper json, OrderNotificationWriter writer) {
        this.json = json;
        this.writer = writer;
    }

    @RabbitListener(
            queues = OrderMessagingTopology.QUEUE,
            ackMode = "AUTO")
    public void receive(Message message) {
        final OrderCreatedEvent event;

        try {
            event = json.readValue(
                    message.getBody(), OrderCreatedEvent.class);
            event.validate();
        } catch (Exception ex) {
            log.error(
                    "MQ_REJECT invalid event messageId={} cause={}",
                    message.getMessageProperties().getMessageId(),
                    ex.getClass().getSimpleName());

            throw new AmqpRejectAndDontRequeueException(
                    "INVALID_EVENT");
        }

        for (int attempt = 1; attempt <= 3; attempt++) {
            try {
                boolean created = writer.accept(event);

                log.info("{} eventId={} orderId={}",
                        created ? "MQ_CONSUMED" : "MQ_DUPLICATE",
                        event.eventId(), event.data().orderId());
                return;
            } catch (Exception ex) {
                if (ex instanceof DataIntegrityViolationException
                        && writer.isDuplicate(event)) {
                    log.info(
                            "MQ_DUPLICATE eventId={} orderId={}",
                            event.eventId(), event.data().orderId());
                    return;
                }

                log.warn(
                        "MQ_CONSUME_RETRY eventId={} orderId={} attempt={} cause={}",
                        event.eventId(), event.data().orderId(),
                        attempt, ex.getClass().getSimpleName());

                if (attempt == 3) {
                    break;
                }

                try {
                    Thread.sleep(200L * attempt);
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    throw new IllegalStateException(
                            "CONSUMER_INTERRUPTED", interrupted);
                }
            }
        }

        log.error("MQ_DEAD_LETTER eventId={} orderId={}",
                event.eventId(), event.data().orderId());

        throw new AmqpRejectAndDontRequeueException(
                "CONSUME_FAILED_AFTER_3_ATTEMPTS");
    }
}