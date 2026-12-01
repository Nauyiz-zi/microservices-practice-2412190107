package com.zjgsu.zy.messaging;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import org.slf4j.*;
import org.springframework.amqp.core.*;
import org.springframework.amqp.rabbit.connection.CorrelationData;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.scheduling.annotation.*;
import org.springframework.stereotype.Component;

@Component
@EnableScheduling
@ConditionalOnProperty(
        name = "messaging.enabled",
        havingValue = "true")
public class OrderEventPublisher {
    private static final Logger log =
            LoggerFactory.getLogger(OrderEventPublisher.class);

    private final OrderOutboxRepository outbox;
    private final RabbitTemplate rabbit;

    public OrderEventPublisher(
            OrderOutboxRepository outbox, RabbitTemplate rabbit) {
        this.outbox = outbox;
        this.rabbit = rabbit;
    }

    @Scheduled(fixedDelay = 3000)
    public void publishPending() {
        var pending = outbox
                .findTop20BySentFalseAndNextAttemptAtLessThanEqualOrderByCreatedAtAsc(
                        Instant.now());

        for (var row : pending) {
            try {
                var properties = new MessageProperties();
                properties.setContentType("application/json");
                properties.setContentEncoding("UTF-8");
                properties.setMessageId(row.eventId);
                properties.setDeliveryMode(
                        MessageDeliveryMode.PERSISTENT);

                var correlation = new CorrelationData(
                        row.eventId + ":" + UUID.randomUUID());

                rabbit.send(
                        OrderMessagingTopology.EXCHANGE,
                        OrderMessagingTopology.KEY,
                        new Message(
                                row.payload.getBytes(StandardCharsets.UTF_8),
                                properties),
                        correlation);

                var confirm = correlation.getFuture()
                        .get(5, TimeUnit.SECONDS);

                if (!confirm.isAck()
                        || correlation.getReturned() != null) {
                    throw new IllegalStateException(
                            "BROKER_NACK_OR_UNROUTABLE");
                }
            } catch (Exception ex) {
                if (ex instanceof InterruptedException) {
                    Thread.currentThread().interrupt();
                    return;
                }

                row.attempts++;
                row.nextAttemptAt = Instant.now().plusSeconds(
                        Math.min(60,
                                1L << Math.min(row.attempts, 6)));

                outbox.saveAndFlush(row);

                log.warn(
                        "MQ_RETRY eventId={} orderId={} attempts={} cause={}",
                        row.eventId, row.orderId, row.attempts,
                        ex.getClass().getSimpleName());
                continue;
            }

            row.sent = true;
            row.attempts++;
            outbox.saveAndFlush(row);

            log.info("MQ_PUBLISHED eventId={} orderId={}",
                    row.eventId, row.orderId);
        }
    }
}